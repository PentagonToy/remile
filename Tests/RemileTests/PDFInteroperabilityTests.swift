import CoreText
import PDFKit
import SwiftUI
import XCTest
@testable import Remile

@MainActor final class PDFInteroperabilityTests: XCTestCase {
    private func fixture(_ text: String, pages: Int = 2, blankLastPage: Bool = false) throws -> Data {
        _ = NSApplication.shared
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let writer = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        for index in 0..<pages {
            writer.beginPDFPage(nil)
            if !blankLastPage || index != pages - 1 {
                for (lineIndex, text) in text.components(separatedBy: .newlines).enumerated() {
                    writer.textPosition = CGPoint(x: 72, y: 700 - CGFloat(lineIndex) * 28)
                    let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 16)])
                    CTLineDraw(CTLineCreateWithAttributedString(line), writer)
                }
            }
            writer.endPDFPage()
        }
        writer.closePDF()
        return data as Data
    }

    private func temporaryFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remile-pdf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("Review.pdf")
    }

    func testMetadataFollowsSymlinksAndDetectsAtomicReplacement() throws {
        let url = try temporaryFile()
        try fixture("First").write(to: url, options: .atomic)
        let link = url.deletingLastPathComponent().appendingPathComponent("Alias.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let version = try PDFFileAccess.Version(link)
        XCTAssertNil(try PDFFileAccess.read(link, since: version))
        let updated = try fixture("Second")
        try updated.write(to: url, options: .atomic)
        XCTAssertEqual(try PDFFileAccess.read(link, since: version)?.data, updated)
    }

    func testExternalRefreshUsesMetadataAndKeepsPendingAnnotations() async throws {
        let url = try temporaryFile(), first = try fixture("Original document")
        try first.write(to: url, options: .atomic)
        let reader = ReadingSession()
        try reader.open(url, recordRecent: false)
        let pdf = PDFSession(); pdf.load(first); reader.pdfSession = pdf
        defer { pdf.stop() }
        let version = try PDFFileAccess.Version(url)
        XCTAssertNil(try PDFFileAccess.read(url, since: version))

        let updated = try fixture("Changed in another app")
        try updated.write(to: url, options: .atomic)
        try await reader.refreshPDFFile()
        XCTAssertEqual(reader.bytes, updated)
        XCTAssertTrue(pdf.document?.string?.contains("Changed in another app") == true)
        XCTAssertFalse(reader.dirty || reader.pdfChangedOutside)

        let page = try XCTUnwrap(pdf.document?.page(at: 0))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        view.document = pdf.document; pdf.attach(view)
        pdf.beginComment(); pdf.draft = "Keep this note"; pdf.author = "Reader"; pdf.saveComment()
        let note = try XCTUnwrap(page.annotations.first { $0.contents == "Keep this note" })
        XCTAssertTrue(reader.dirty)
        let secondUpdate = try fixture("Another external edit")
        try secondUpdate.write(to: url, options: .atomic)
        try await reader.refreshPDFFile()
        XCTAssertTrue(reader.pdfChangedOutside)
        XCTAssertTrue(page.annotations.contains { $0 === note })
        XCTAssertEqual(reader.bytes, updated)

        try await reader.refreshPDFFile(discardingLocalChanges: true)
        XCTAssertEqual(reader.bytes, secondUpdate)
        XCTAssertFalse(reader.pdfChangedOutside || reader.dirty)
        XCTAssertTrue(pdf.document?.page(at: 0)?.annotations.isEmpty == true)
    }

    func testContextNoteSavesAtTheClickedPageAndRejectsAnUnfinishedOrStaleMenu() throws {
        let url = try temporaryFile()
        let bytes = try fixture("A selectable answer", blankLastPage: true)
        try bytes.write(to: url)
        let reader = ReadingSession()
        try reader.open(url, recordRecent: false)
        let session = PDFSession()
        session.load(bytes)
        reader.pdfSession = session
        defer { session.stop() }

        let document = try XCTUnwrap(session.document)
        let first = try XCTUnwrap(document.page(at: 0))
        let blank = try XCTUnwrap(document.page(at: 1))
        let frame = CGRect(x: 0, y: 0, width: 690, height: 860)
        let view = PDFSelectionView(frame: frame)
        view.document = document
        view.displayMode = .singlePage
        view.autoScales = false
        view.scaleFactor = 1
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.orderOut(nil) }
        session.attach(view)
        view.selectionActions.addNoteAt = { page, point in session.beginComment(on: page, at: point) }
        view.selectionActions.highlight = { _, _ in XCTFail("No selection should be highlighted") }

        let crop = blank.bounds(for: .cropBox)
        let nearEdge = CGPoint(x: crop.minX + 4, y: crop.maxY - 5)
        view.go(to: blank)
        view.layoutDocumentView()
        let location = view.convert(view.convert(nearEdge, from: blank), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(RemileContextMenus.menu(for: event, from: view))
        let item = try XCTUnwrap(menu.item(withTitle: "Add Note Here…"))
        XCTAssertNil(menu.item(withTitle: "Translate Selection…"))
        XCTAssertTrue(try XCTUnwrap(menu.item(withTitle: "Highlight Colour")).isEnabled)
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(item.isEnabled)

        view.go(to: first)
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        XCTAssertEqual(session.draftContext, "Page 2")
        XCTAssertTrue(blank.annotations.isEmpty)
        session.draft = "Check your assumption."
        session.beginComment(on: first, at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(session.draftContext, "Page 2")
        XCTAssertEqual(session.draft, "Check your assumption.")
        session.saveComment()
        XCTAssertTrue(reader.save())

        let reopened = try XCTUnwrap(PDFDocument(url: url))
        let note = try XCTUnwrap(reopened.page(at: 1)?.annotations.first { $0.contents == "Check your assumption." })
        XCTAssertEqual(note.bounds.minX, crop.minX, accuracy: 0.5)
        XCTAssertEqual(note.bounds.maxY, crop.maxY, accuracy: 0.5)
        XCTAssertTrue(try XCTUnwrap(reopened.page(at: 0)).annotations.isEmpty)

        view.document = reopened
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        XCTAssertNil(session.draftContext)
    }

    func testUnfinishedNoteAndInvalidExternalFileArePreserved() async throws {
        let url = try temporaryFile(), original = try fixture("Original")
        try original.write(to: url, options: .atomic)
        let reader = ReadingSession(); try reader.open(url, recordRecent: false)
        let session = PDFSession(); session.load(original); reader.pdfSession = session
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 800)); view.document = session.document; session.attach(view)
        defer { session.stop() }
        session.beginComment(); session.draft = "Unfinished note"
        XCTAssertNotNil(session.draftContext)
        XCTAssertFalse(reader.save())
        XCTAssertEqual(reader.pdfSaveFailure?.offersCopy, false)
        XCTAssertEqual(try Data(contentsOf: url), original)
        try fixture("External edit").write(to: url, options: .atomic)
        try await reader.refreshPDFFile()
        XCTAssertEqual(session.draft, "Unfinished note")
        XCTAssertEqual(reader.bytes, original)
        XCTAssertTrue(reader.pdfChangedOutside)

        session.cancelComment()
        try Data("not a PDF".utf8).write(to: url, options: .atomic)
        do { try await reader.refreshPDFFile(); XCTFail("A corrupt replacement must not replace the open PDF") }
        catch { XCTAssertEqual(reader.bytes, original) }
        XCTAssertEqual(session.document?.pageCount, 2)
    }

    func testSaveConflictPreservesBothPDFsAndReloadRequiresConfirmation() async throws {
        let url = try temporaryFile(), original = try fixture("Original")
        let external = try fixture("Their edits")
        try original.write(to: url, options: .atomic)
        let reader = ReadingSession()
        try reader.open(url, recordRecent: false)
        let pdf = PDFSession(); pdf.load(original); reader.pdfSession = pdf
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 800)); view.document = pdf.document; pdf.attach(view)
        defer { pdf.stop() }
        pdf.beginComment()
        let note = "Keep this feedback."
        pdf.draft = note
        pdf.saveComment()
        XCTAssertTrue(pdf.hasPendingAnnotations)
        try external.write(to: url, options: .atomic)

        XCTAssertFalse(reader.save())
        let local = reader.bytes
        XCTAssertNotEqual(local, original)
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: local)?.page(at: 0))
            .annotations.contains { $0.contents == note })
        XCTAssertTrue(reader.pdfChangedOutside)
        XCTAssertTrue(reader.dirty)
        XCTAssertEqual(try Data(contentsOf: url), external)

        let copy = url.deletingLastPathComponent().appendingPathComponent("Review copy.pdf")
        XCTAssertTrue(reader.saveCopy(to: copy))
        XCTAssertEqual(try Data(contentsOf: copy), local)
        XCTAssertTrue(reader.pdfChangedOutside)
        XCTAssertEqual(reader.url, url)

        reader.reloadPDFFile()
        XCTAssertTrue(reader.confirmsPDFReload)
        reader.reloadPDFFile(confirmedFor: UUID())
        XCTAssertTrue(reader.confirmsPDFReload)
        XCTAssertEqual(reader.bytes, local)
        reader.reloadPDFFile(confirmedFor: reader.identity)
        reader.checkPDFFile()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while reader.bytes != external, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(reader.bytes, external)
        XCTAssertFalse(reader.dirty)
        XCTAssertFalse(reader.pdfChangedOutside)
        XCTAssertFalse(reader.confirmsPDFReload)
        XCTAssertEqual(try Data(contentsOf: copy), local)
    }

    func testDeniedPDFWriteOffersCopyWithoutReplacingTheOriginal() throws {
        let url = try temporaryFile(), original = try fixture("Read-only file")
        try original.write(to: url, options: .atomic)
        let reader = ReadingSession(validateWrite: { throw CocoaError(.fileWriteNoPermission) })
        try reader.open(url, recordRecent: false)
        let edited = try fixture("Kept edits")
        reader.document.content = .pdf(edited)

        XCTAssertFalse(reader.save())
        XCTAssertEqual(reader.pdfSaveFailure?.offersCopy, true)
        XCTAssertEqual(reader.bytes, edited)
        XCTAssertEqual(try Data(contentsOf: url), original)

        let copy = url.deletingLastPathComponent().appendingPathComponent("Editable copy.pdf")
        XCTAssertTrue(reader.saveCopy(to: copy))
        XCTAssertNil(reader.pdfSaveFailure)
        XCTAssertEqual(try Data(contentsOf: copy), edited)
        XCTAssertTrue(reader.dirty)
    }

    func testReplaceBodyTextKeepsFontAndPositionAndSavesSearchableText() async throws {
        let line = "Student answer: explain the answer and assumptions."
        let bytes = try fixture(line)
        let url = try temporaryFile()
        try bytes.write(to: url)
        let reader = ReadingSession()
        try reader.open(url, recordRecent: false)
        let session = PDFSession()
        session.load(bytes)
        reader.pdfSession = session
        let undo = UndoManager()
        undo.groupsByEvent = false
        session.undoManager = undo
        session.isEditing = true
        defer { session.stop() }

        let document = try XCTUnwrap(session.document)
        let first = try XCTUnwrap(document.page(at: 0))
        let source = try XCTUnwrap(first.string) as NSString
        let original = try XCTUnwrap(first.selection(for: source.range(of: "answer")))
        let suffix = try XCTUnwrap(first.selection(for: source.range(of: "explain")))
        let font = try XCTUnwrap(original.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)

        undo.beginUndoGrouping()
        do {
            let prepared = try await session.prepareTextEdit(selection: original, in: document)
            try await session.replaceText("reason", with: prepared)
        } catch {
            undo.endUndoGrouping()
            throw error
        }
        undo.endUndoGrouping()
        XCTAssertNotEqual(session.committedData, bytes)
        undo.undo()
        XCTAssertEqual(session.document?.page(at: 0)?.string, line)
        undo.redo()
        XCTAssertTrue(reader.save())

        let saved = try XCTUnwrap(PDFDocument(url: url))
        let revised = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(revised.string, "Student reason: explain the answer and assumptions.")
        XCTAssertEqual(saved.page(at: 1)?.string, line)
        XCTAssertEqual(saved.findString("answer", withOptions: [.caseInsensitive]).flatMap(\.pages).map { saved.index(for: $0) }, [0, 1, 1])
        let found = try XCTUnwrap(saved.findString("reason", withOptions: []).first)
        XCTAssertEqual(found.string, "reason")
        let revisedFont = try XCTUnwrap(found.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(revisedFont.fontName, font.fontName)
        XCTAssertEqual(revisedFont.pointSize, font.pointSize)
        let following = try XCTUnwrap(saved.findString("explain", withOptions: []).first)
        XCTAssertEqual(following.bounds(for: revised).minX, suffix.bounds(for: first).minX, accuracy: 0.1)
    }

    func testRemovingBodyTextAndRejectingUnavailableGlyphs() throws {
        let bytes = try fixture("Final answer", pages: 1)
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        let page = try XCTUnwrap(document.page(at: 0))
        let text = try XCTUnwrap(page.string)
        let original = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: text.utf16.count)))
        let selection = try PDFTextReplacement.selection(from: original, in: document)
        let prepared = try PDFTextReplacement.prepare(in: bytes, selection: selection)
        XCTAssertThrowsError(try prepared.replace(with: "答"))
        let changed = try prepared.replace(with: "")
        let saved = try XCTUnwrap(PDFDocument(data: changed))
        XCTAssertTrue(saved.page(at: 0)?.string?.isEmpty ?? true)
        XCTAssertTrue(saved.findString("Final answer", withOptions: []).isEmpty)
    }

    func testPreparingBodyEditRejectsUnsupportedFontBeforeInputAndKeepsNotesPending() async throws {
        var unsupported = try fixture("Final answer", pages: 1)
        let encoding = Data("/MacRomanEncoding".utf8)
        let range = try XCTUnwrap(unsupported.range(of: encoding))
        unsupported.replaceSubrange(range, with: Data("/StandardEncoding".utf8))
        let unsupportedPDF = try XCTUnwrap(PDFDocument(data: unsupported))
        let page = try XCTUnwrap(unsupportedPDF.page(at: 0))
        let text = try XCTUnwrap(page.string) as NSString
        let selected = try XCTUnwrap(page.selection(for: text.range(of: "answer")))
        let selection = try PDFTextReplacement.selection(from: selected, in: unsupportedPDF)
        XCTAssertThrowsError(try PDFTextReplacement.prepare(in: unsupported, selection: selection)) { error in
            guard case PDFTextReplacement.Failure.format = error else { return XCTFail("Unexpected error: \(error)") }
        }

        let session = PDFSession()
        session.load(try fixture("Final answer", pages: 1))
        session.isEditing = true
        defer { session.stop() }
        let document = try XCTUnwrap(session.document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 690, height: 860))
        view.document = document
        session.attach(view)
        let editablePage = try XCTUnwrap(document.page(at: 0))
        let original = try XCTUnwrap(editablePage.selection(for: NSRange(location: 6, length: 6)))
        session.beginComment(on: editablePage, at: CGPoint(x: 70, y: 430))
        session.draft = "Check your assumption."
        session.saveComment()
        XCTAssertTrue(session.hasPendingAnnotations)
        let prepared = try await session.prepareTextEdit(selection: original, in: document)
        XCTAssertTrue(session.hasPendingAnnotations)
        XCTAssertNil(session.committedData)

        session.beginComment(on: editablePage, at: CGPoint(x: 70, y: 390))
        session.draft = "Explain this step."
        session.saveComment()
        do {
            try await session.replaceText("near", with: prepared)
            XCTFail("A replacement prepared before a new note should expire")
        } catch PDFTextReplacement.Failure.changed {}
        XCTAssertEqual(editablePage.string, "Final answer")
        XCTAssertEqual(editablePage.annotations.filter(PDFSession.isReviewComment).compactMap(\.contents),
                       ["Check your assumption.", "Explain this step."])

        let current = try await session.prepareTextEdit(selection: original, in: document)
        try await session.replaceText("near", with: current)
        let changed = try XCTUnwrap(session.document?.page(at: 0))
        XCTAssertEqual(changed.string, "Final near")
        // PDFKit can expose a note's Popup companion with the same contents after reopening.
        XCTAssertEqual(changed.annotations.filter(PDFSession.isReviewComment).compactMap(\.contents),
                       ["Check your assumption.", "Explain this step."])
    }

    func testReaderMenuPrioritizesTextAndOffersReplacementOnlyForOneLine() async throws {
        let url = try temporaryFile()
        try fixture("First answer\nSecond answer", pages: 1).write(to: url)
        let reader = ReadingSession()
        try reader.open(url, recordRecent: false)
        let session = PDFSession()
        let frame = CGRect(x: 0, y: 0, width: 900, height: 720)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let controller = NSHostingController(rootView: RefreshReaderHost(reader: reader, session: session))
        controller.sizingOptions = []
        window.contentViewController = controller
        window.setContentSize(frame.size)
        defer { session.stop(); window.orderOut(nil) }

        func canvas(in view: NSView) -> PDFSelectionView? {
            (view as? PDFSelectionView) ?? view.subviews.lazy.compactMap(canvas).first
        }
        for _ in 0..<40 where canvas(in: controller.view)?.document == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let view = try XCTUnwrap(canvas(in: controller.view))
        let document = try XCTUnwrap(view.document)
        let page = try XCTUnwrap(document.page(at: 0))
        session.toggleEditing()
        for _ in 0..<40 where view.selectionActions.replaceText == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        view.layoutDocumentView()

        let text = try XCTUnwrap(page.string) as NSString
        let oneLine = try XCTUnwrap(page.selection(for: text.range(of: "First answer")))
        XCTAssertTrue(session.canReplaceText)
        XCTAssertNotNil(view.selectionActions.replaceText)
        let editable = try PDFTextReplacement.selection(from: oneLine, in: document)
        XCTAssertEqual(editable.text, "First answer")
        XCTAssertEqual(editable.range, text.range(of: "First answer"))
        let bounds = oneLine.bounds(for: page)
        let point = view.convert(view.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: page), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))

        view.setCurrentSelection(oneLine, animate: false)
        let menu = try XCTUnwrap(view.menu(for: click))
        XCTAssertEqual(menu.items.first?.title, "Copy")
        XCTAssertEqual(menu.item(withTitle: "Replace Text…")?.isEnabled, true)
        if #available(macOS 26.0, *) {
            XCTAssertEqual(menu.items.last?.title, "Copy Table")
        }

        let bothLines = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: text.length)))
        view.setCurrentSelection(bothLines, animate: false)
        let multiLineMenu = try XCTUnwrap(view.menu(for: click))
        XCTAssertNil(multiLineMenu.item(withTitle: "Replace Text…"))
        XCTAssertTrue(try XCTUnwrap(multiLineMenu.item(withTitle: "Add Note…")).isEnabled)

        view.setCurrentSelection(oneLine, animate: false)
        let secondWord = try XCTUnwrap(page.selection(for: text.range(of: "Second")))
        let second = secondWord.bounds(for: page)
        let secondClick = view.convert(view.convert(CGPoint(x: second.midX, y: second.midY), from: page), to: nil)
        let outsideSelection = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: secondClick, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
        let secondMenu = try XCTUnwrap(view.menu(for: outsideSelection))
        XCTAssertEqual(view.currentSelection?.string, "Second")
        XCTAssertEqual(secondMenu.item(withTitle: "Replace Text…")?.isEnabled, true)

        let blankPoint = view.convert(view.convert(CGPoint(x: 400, y: 600), from: page), to: nil)
        let blankClick = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: blankPoint, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 1, pressure: 1))
        let blankMenu = try XCTUnwrap(view.menu(for: blankClick))
        XCTAssertNil(view.currentSelection)
        XCTAssertNil(blankMenu.item(withTitle: "Replace Text…"))
        XCTAssertEqual(blankMenu.item(withTitle: "Add Note Here…")?.isEnabled, true)
    }

    func testRefreshKeepsTheVisiblePDFDestination() async throws {
        let defaults = UserDefaults.standard, savedMarkers = UserDefaults.standard.object(forKey: "pdf.readingPositions")
        defer { defaults.set(savedMarkers, forKey: "pdf.readingPositions") }
        func reviewed(_ text: String) throws -> Data {
            let document = try XCTUnwrap(PDFDocument(data: fixture(text, pages: 3)))
            let graph = PDFCommentGraph(document: document), page = try XCTUnwrap(document.page(at: 0))
            let note = PDFNotes.make(text: "Review this evidence", author: "Ada", bounds: CGRect(x: 400, y: 600, width: 24, height: 24))
            page.addAnnotation(note); graph.add(note, parent: nil)
            return try graph.serialize(document)
        }
        let url = try temporaryFile(), bytes = try reviewed("Original")
        try bytes.write(to: url, options: .atomic)
        let reader = ReadingSession(); try reader.open(url, recordRecent: false)
        let session = PDFSession(); session.sidebar = .comments; session.showsSidebar = true
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
        let controller = NSHostingController(rootView: RefreshReaderHost(reader: reader, session: session))
        controller.sizingOptions = []; window.contentViewController = controller
        window.setContentSize(NSSize(width: 1100, height: 720))
        controller.view.layoutSubtreeIfNeeded()
        defer { session.stop(); window.orderOut(nil) }
        func pdfView(_ view: NSView) -> PDFView? {
            if let pdf = view as? PDFView { return pdf }
            return view.subviews.lazy.compactMap(pdfView).first
        }
        for _ in 0..<20 where pdfView(controller.view)?.document == nil { try await Task.sleep(for: .milliseconds(10)) }
        let view = try XCTUnwrap(pdfView(controller.view))
        for _ in 0..<30 where view.autoScales { try await Task.sleep(for: .milliseconds(10)) }
        view.layoutDocumentView()
        let page = try XCTUnwrap(session.document?.page(at: 1))
        view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: 760)))
        let before = try XCTUnwrap(view.currentDestination)
        XCTAssertTrue(before.page === page)
        session.persistReadingPosition()
        let updated = try reviewed("External edit")
        try updated.write(to: url, options: .atomic)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        for _ in 0..<100 {
            if reader.bytes == updated, view.document === session.document, let destination = view.currentDestination,
               destination.page === session.document?.page(at: 1), abs(destination.point.y - before.point.y) < 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let after = try XCTUnwrap(view.currentDestination)
        XCTAssertTrue(after.page === session.document?.page(at: 1))
        XCTAssertEqual(after.point.y, before.point.y, accuracy: 2)
    }

    func testReadingPositionCoalescesPageChangesAndFlushesWhenDetached() async throws {
        let url = try temporaryFile()
        let session = PDFSession()
        session.readingURL = url
        session.load(try fixture("Reading position", pages: 3))
        let frame = CGRect(x: 0, y: 0, width: 640, height: 840)
        let view = PDFView(frame: frame)
        view.displayMode = .singlePage
        view.document = session.document
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { session.stop(); window.orderOut(nil) }
        view.layoutDocumentView()
        session.attach(view)

        view.go(to: try XCTUnwrap(session.document?.page(at: 1)))
        view.go(to: try XCTUnwrap(session.document?.page(at: 2)))
        for _ in 0..<20 where session.currentPage != 3 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.currentPage, 3)
        XCTAssertNil(PDFReadingPosition.read(url))
        for _ in 0..<100 where PDFReadingPosition.read(url) == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(PDFReadingPosition.read(url)?.page, 2)

        view.go(to: try XCTUnwrap(session.document?.page(at: 0)))
        for _ in 0..<20 where session.currentPage != 1 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(PDFReadingPosition.read(url)?.page, 2)
        session.detach(view)
        XCTAssertEqual(PDFReadingPosition.read(url)?.page, 0)
    }

    func testRefreshCannotApplyAfterCancellationOrDocumentSwitch() async throws {
        let url = try temporaryFile(), original = try fixture("Original")
        try original.write(to: url, options: .atomic)
        let reader = ReadingSession(); try reader.open(url, recordRecent: false)
        try fixture("External edit").write(to: url, options: .atomic)
        let pending = Task { try await reader.refreshPDFFile() }
        await Task.yield()
        reader.cancelPDFRefresh()
        XCTAssertTrue(reader.newMarkdown())
        reader.document.content = .markdown("Keep writing")
        _ = try? await pending.value
        XCTAssertEqual(String(data: reader.bytes, encoding: .utf8), "Keep writing")
        XCTAssertFalse(reader.pdfChangedOutside)
    }

    func testPlainHighlightHasQuoteWithoutCommentAndRetainsAuthoredComment() throws {
        let document = try XCTUnwrap(PDFDocument(data: fixture("Selected text and other words")))
        let page = try XCTUnwrap(document.page(at: 0))
        let selection = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 13)))
        let marks = try PDFEditing.highlights(for: selection, in: document)
        let mark = try XCTUnwrap(marks.first?.1)
        page.addAnnotation(mark)
        XCTAssertNil(mark.contents)
        XCTAssertEqual(PDFSelectionText.quote(for: mark, on: page), "Selected text")
        XCTAssertFalse(PDFSession.isReviewComment(mark))
        mark.contents = "An authored comment"
        XCTAssertTrue(PDFSession.isReviewComment(mark))
        let archive = try PDFCommentExport.capture(document, name: "Review")
        XCTAssertEqual(archive.comments.first?.text, "An authored comment")
        XCTAssertEqual(archive.comments.first?.quote, "Selected text")
        let first = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 8)))
        let last = try XCTUnwrap(page.selection(for: (page.string! as NSString).range(of: "words")))
        let separated = try PDFEditing.highlights(regions: [(page, first.bounds(for: page), "Selected"), (page, last.bounds(for: page), "words")], in: document, color: .yellow)
        XCTAssertEqual(PDFSelectionText.quote(for: try XCTUnwrap(separated.first?.1), on: page), "Selected words")
    }

    func testAsyncReplyImportAndSearchKeepTheWholeConversation() async throws {
        let source = try XCTUnwrap(PDFDocument(data: fixture("Review", pages: 32)))
        let page = try XCTUnwrap(source.page(at: 0))
        let graph = PDFCommentGraph(document: source)
        let root = PDFNotes.make(text: "Check the evidence", author: "Ada", bounds: CGRect(x: 72, y: 600, width: 24, height: 24))
        let reply = PDFNotes.make(text: "Citation added", author: "Grace", bounds: root.bounds)
        page.addAnnotation(root); graph.add(root, parent: nil)
        page.addAnnotation(reply); graph.add(reply, parent: root)
        let bytes = try graph.serialize(source)
        let imported = try XCTUnwrap(PDFDocument(data: bytes))
        var servicedMainActor = false
        let heartbeat = Task { @MainActor in servicedMainActor = true }
        let asynchronous = try await PDFCommentGraph.importing(document: imported, sourceData: bytes)
        XCTAssertTrue(servicedMainActor)
        await heartbeat.value
        let annotations = try XCTUnwrap(imported.page(at: 0)).annotations.filter { $0.type == "Text" }
        let parent = try XCTUnwrap(annotations.first { $0.contents == root.contents })
        let child = try XCTUnwrap(annotations.first { $0.contents == reply.contents })
        XCTAssertEqual(asynchronous.parent(of: child), ObjectIdentifier(parent))
        let reopened = try XCTUnwrap(PDFDocument(data: asynchronous.serialize(imported)))
        XCTAssertEqual(try PDFCommentExport.capture(reopened, name: "Review").comments.count, 2)

        let session = PDFSession(); session.load(bytes); session.loadComments()
        defer { session.stop() }
        for _ in 0..<200 where session.loadingComments { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(session.loadingComments)
        session.noteQuery = "citation"
        XCTAssertEqual(session.visibleThreads.count, 1)
        XCTAssertEqual(session.visibleThreads.first?.root.text, root.contents)
        XCTAssertEqual(session.visibleThreads.first?.replies.count, 1)
        session.noteQuery = "ada"
        XCTAssertEqual(session.visibleThreads.first?.replies.count, 1)
        session.noteQuery = "missing"
        XCTAssertTrue(session.visibleThreads.isEmpty)
        session.noteQuery = ""
        XCTAssertEqual(session.visibleThreads.count, 1)

        let cancelled = Task { try await PDFCommentGraph.importing(document: imported, sourceData: bytes) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled imports must stop") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}

private struct RefreshReaderHost: View {
    @ObservedObject var reader: ReadingSession
    let session: PDFSession
    var body: some View {
        PDFWorkspace(data: reader.bytes, fileURL: reader.url, session: session, readingSession: reader,
                     updateDocument: { reader.document.content = .pdf($0) })
    }
}
