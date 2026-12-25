import XCTest
import AppKit
import Combine
@testable import Remile

@MainActor final class WriterPaginationTests: XCTestCase {
    func testWriterCLIEditPreservesFormattingAndUndo() throws {
        let model = WriterModel()
        let document = NSMutableAttributedString(string: "Heading\nDraft sentence\nEnd", attributes: model.attributes)
        document.addAttribute(.foregroundColor, value: NSColor.blue, range: NSRange(location: 0, length: 7))
        document.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 8, length: 5))
        model.load(text: document, objects: [], paper: model.paper, landscape: false)
        var read = EditorBridge.Request(operation: "read")
        read.sourceExcerpt = EditorSourceRead.Excerpt(startLine: 2, lines: 1, find: nil)
        let excerpt = WriterCommands.handle(read, model: model)
        let revision = try XCTUnwrap(excerpt["sha256"] as? String)
        var edit = EditorBridge.Request(operation: "edit")
        edit.find = "Draft"
        edit.source = "Revised"
        edit.expectedSHA256 = revision
        edit.dryRun = true
        let preview = WriterCommands.handle(edit, model: model)
        XCTAssertEqual(preview["changed"] as? Bool, true)
        XCTAssertEqual(preview["sha256"] as? String, revision)
        XCTAssertEqual(model.storage.string, document.string)
        XCTAssertFalse(model.dirty)

        edit.dryRun = false
        let applied = WriterCommands.handle(edit, model: model)
        XCTAssertEqual(applied["changed"] as? Bool, true)
        XCTAssertNotEqual(applied["sha256"] as? String, revision)
        XCTAssertEqual(model.storage.string, "Heading\nRevised sentence\nEnd")
        XCTAssertEqual(model.storage.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor, .blue)
        XCTAssertEqual(model.storage.attribute(.foregroundColor, at: 13, effectiveRange: nil) as? NSColor, .red)
        XCTAssertEqual(WriterCommands.handle(edit, model: model)["code"] as? String, "source_conflict")
        model.undo.undo()
        XCTAssertTrue(model.storage.isEqual(to: document))
    }

    func testWriterCLIEditProtectsInlineObjects() throws {
        let model = WriterModel()
        let attachment = NSTextAttachment()
        let document = NSAttributedString(attachment: attachment)
        model.load(text: document, objects: [], paper: model.paper, landscape: false)
        let status = WriterCommands.handle(EditorBridge.Request(operation: "status"), model: model)
        var edit = EditorBridge.Request(operation: "edit")
        edit.start = 0
        edit.length = 1
        edit.source = "text"
        edit.expectedSHA256 = try XCTUnwrap(status["sha256"] as? String)
        for dryRun in [true, false] {
            edit.dryRun = dryRun
            XCTAssertEqual(WriterCommands.handle(edit, model: model)["code"] as? String, "invalid_range")
        }
        XCTAssertEqual(model.storage.string, document.string)
        XCTAssertTrue(model.storage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment === attachment)
        XCTAssertFalse(model.undo.canUndo)
    }

    func testHorizontalRuleReplacesTheMarkerAndSupportsUndo() throws {
        let (model, desk, window) = makeDesk(size: CGSize(width: 900, height: 800))
        defer { desk.suspend(); window.contentView = nil }
        let source = "\\----"
        model.replaceBody(NSAttributedString(string: source, attributes: model.attributes))
        let text = try XCTUnwrap(model.canvas?.sheets.first?.text)
        window.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        text.insertNewline(nil)
        XCTAssertEqual(model.storage.string, "\u{FFFC}\n")
        let attachment = try XCTUnwrap(model.storage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertGreaterThan(attachment.bounds.width, 100)
        model.undo.undo()
        XCTAssertEqual(model.storage.string, source)
    }

    func testWriterSavingThroughAnAliasChecksTheCurrentDOCXBeforeReplacingIt() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.docx")
        let alias = folder.appendingPathComponent("alias.docx")
        let copy = folder.appendingPathComponent("copy.docx")
        let writer = WriterModel()
        let canvas = WriterCanvas(model: writer)
        canvas.rebuild()
        defer { canvas.suspend() }
        writer.replaceBody(NSAttributedString(string: "Initial draft"))
        XCTAssertTrue(writer.save(to: source), writer.error ?? "")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)

        writer.replaceBody(NSAttributedString(string: "Saved through the alias"))
        XCTAssertTrue(writer.save(to: alias), writer.error ?? "")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: alias.path))
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: alias))

        let otherWriter = WriterModel()
        let otherCanvas = WriterCanvas(model: otherWriter)
        otherCanvas.rebuild()
        defer { otherCanvas.suspend() }
        otherWriter.replaceBody(NSAttributedString(string: "Edited elsewhere"))
        XCTAssertTrue(otherWriter.save(to: source), otherWriter.error ?? "")
        let outside = try Data(contentsOf: source)
        writer.replaceBody(NSAttributedString(string: "Keep my unsaved changes"))
        XCTAssertFalse(writer.save(to: alias))
        XCTAssertTrue(writer.dirty)
        XCTAssertTrue(writer.error?.contains("changed outside Writer") == true)
        XCTAssertEqual(try Data(contentsOf: source), outside)
        XCTAssertTrue(writer.save(to: copy), writer.error ?? "")
        XCTAssertFalse(writer.dirty)
        XCTAssertEqual(try Data(contentsOf: source), outside)
    }

    func testOpeningWriterDOCXRestoresItsNativeSnapshot() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Draft.docx")
        let writer = WriterModel()
        let canvas = WriterCanvas(model: writer)
        canvas.rebuild()
        defer { canvas.suspend() }
        writer.replaceBody(NSAttributedString(string: "Native Writer snapshot"))
        writer.resizePaper(writer.paper, landscape: true)
        XCTAssertTrue(writer.save(to: url), writer.error ?? "")

        let reopened = WriterModel()
        let didOpen = await reopened.openFile(url)
        XCTAssertTrue(didOpen, reopened.error ?? "")
        XCTAssertEqual(reopened.storage.string, "Native Writer snapshot")
        XCTAssertTrue(reopened.landscape)
        XCTAssertEqual(reopened.url, url)
        XCTAssertFalse(reopened.dirty)
    }

    func testEditingSavedWriterDOCXPreservesLayoutAndRejectsStaleRevision() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Draft.docx")
        let writer = WriterModel()
        let canvas = WriterCanvas(model: writer)
        canvas.rebuild()
        defer { canvas.suspend() }
        let document = NSMutableAttributedString(string: "Heading\nDraft sentence\nEnd", attributes: writer.attributes)
        document.addAttribute(.foregroundColor, value: NSColor.blue, range: NSRange(location: 0, length: 7))
        writer.replaceBody(document)
        writer.resizePaper(writer.paper, landscape: true)
        let shape = WriterObject(kind: .rectangle)
        writer.insertObject(shape)
        XCTAssertTrue(writer.save(to: url), writer.error ?? "")

        let original = try Data(contentsOf: url)
        let excerpt = try await WriterDiskCommands.read(url, excerpt: .init(lines: 1, find: "Draft"))
        XCTAssertEqual(excerpt["source"] as? String, "Draft sentence")
        let revision = try XCTUnwrap(excerpt["sha256"] as? String)
        var request = EditorBridge.Request(operation: "edit-path")
        request.expectedSHA256 = revision
        request.find = "Draft"
        request.source = "Revised"
        let edit = try await WriterDiskCommands.prepare(request, at: url)
        let preview = try WriterDiskCommands.finish(edit, at: url, dryRun: true)
        XCTAssertEqual(preview["sha256"] as? String, revision)
        XCTAssertEqual(preview["changed"] as? Bool, true)
        XCTAssertEqual(try Data(contentsOf: url), original)

        let applied = try WriterDiskCommands.finish(edit, at: url, dryRun: false)
        XCTAssertNotEqual(applied["sha256"] as? String, revision)
        let archive = try WordArchive(Data(contentsOf: url))
        XCTAssertTrue(String(decoding: try archive.read("word/document.xml"), as: UTF8.self).contains("Revised sentence"))
        XCTAssertThrowsError(try WriterDiskCommands.finish(edit, at: url, dryRun: false)) { error in
            XCTAssertEqual((error as? EditorSourceMutation.Failure)?.code, "source_conflict")
        }

        let reopened = WriterModel()
        let didOpen = await reopened.openFile(url)
        XCTAssertTrue(didOpen, reopened.error ?? "")
        XCTAssertEqual(reopened.storage.string, "Heading\nRevised sentence\nEnd")
        XCTAssertEqual(reopened.storage.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor, .blue)
        XCTAssertTrue(reopened.landscape)
        XCTAssertEqual(reopened.objects.map(\.id), [shape.id])
    }

    func testCaretInSameStyleDoesNotPublishToolbarChanges() throws {
        let (model, desk, window) = makeDesk(size: CGSize(width: 900, height: 800))
        defer { desk.suspend(); window.contentView = nil }
        let canvas = try XCTUnwrap(model.canvas)
        let paper = try XCTUnwrap(canvas.sheets.first)
        model.reflectStyle(paper.text)
        var notifications = 0
        let observation = model.objectWillChange.sink { notifications += 1 }
        defer { observation.cancel() }
        for _ in 0..<25 {
            model.choose(nil)
            model.reflectStyle(paper.text)
        }
        XCTAssertEqual(notifications, 0)

        var attributes = paper.text.typingAttributes
        attributes[.font] = WriterFont.styled(model.font.family, size: 18, bold: false, italic: false)
        paper.text.typingAttributes = attributes
        model.reflectStyle(paper.text)
        XCTAssertEqual(model.size, 18)
        XCTAssertGreaterThan(notifications, 0)
    }

    func testNonWrappingObjectsUpdateTrailingPagesDuringSynchronisation() {
        _ = NSApplication.shared
        let model = WriterModel()
        let canvas = WriterCanvas(model: model)
        defer { canvas.suspend() }
        canvas.rebuild()
        var shape = WriterObject(kind: .rectangle)
        shape.page = 2
        model.insertObject(shape)
        canvas.synchronise()
        XCTAssertEqual(canvas.sheets.count, 3)
        model.deleteShape()
        canvas.synchronise()
        XCTAssertEqual(canvas.sheets.count, 1)
    }

    func testQueuedPaginationDoesNotReopenSuspendedCanvas() async {
        _ = NSApplication.shared
        let model = WriterModel()
        let canvas = WriterCanvas(model: model)
        canvas.rebuild()
        canvas.textDidChange(Notification(name: NSText.didChangeNotification))
        canvas.suspend()
        await Task.yield()
        XCTAssertTrue(canvas.sheets.isEmpty)
        XCTAssertNil(model.canvas)
    }

    func testWriterStartsWithWholePageCentredInTheViewport() async throws {
        for size in [CGSize(width: 1500, height: 1180), CGSize(width: 500, height: 850)] {
            let (model, desk, window) = makeDesk(size: size)
            defer { desk.suspend(); window.contentView = nil }
            let page = try XCTUnwrap(model.canvas?.sheets.first)
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(10))
                let frame = desk.convert(page.bounds, from: page)
                let viewport = desk.convert(desk.scroll.contentView.bounds, from: desk.scroll.contentView)
                if abs(model.zoom - 1) > 0.001 && abs(frame.midY - viewport.midY) <= 1 { break }
            }
            let frame = desk.convert(page.bounds, from: page)
            let viewport = desk.convert(desk.scroll.contentView.bounds, from: desk.scroll.contentView)
            let geometry = "Viewport \(viewport), page \(frame), zoom \(model.zoom)"
            XCTAssertEqual(frame.midX, viewport.midX, accuracy: 1, geometry)
            XCTAssertEqual(frame.midY, viewport.midY, accuracy: 1, geometry)
            XCTAssertLessThanOrEqual(frame.width, viewport.width)
            XCTAssertLessThanOrEqual(frame.height, viewport.height)
            if size.width > 1000 { XCTAssertGreaterThan(model.zoom, 1) }
            else { XCTAssertLessThan(model.zoom, 1) }

            model.resizePaper(PaperSize.a4.rawValue, landscape: true)
            desk.update()
            let insets = WriterCanvas.pageInsets
            let paper = model.pageSize
            let clipSize = desk.scroll.contentView.frame.size
            let target = min(2, clipSize.width / (paper.width + 2 * insets.width),
                             clipSize.height / (paper.height + 2 * insets.height))
            for _ in 0..<20 where abs(desk.scroll.magnification - target) > 0.002 {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(desk.scroll.magnification, target, accuracy: 0.002)
        }
    }

    func testDefaultFitKeepsTheWholePageVisibleInAPortraitViewport() throws {
        let (model, desk, window) = makeDesk(size: CGSize(width: 400, height: 1200))
        defer { desk.suspend(); window.contentView = nil }
        model.setZoom(1.5); desk.update()
        model.fitPage()
        let page = try XCTUnwrap(model.canvas?.sheets.first)
        let frame = desk.convert(page.bounds, from: page)
        let visible = desk.convert(desk.scroll.contentView.bounds, from: desk.scroll.contentView)
        XCTAssertTrue(visible.insetBy(dx: -1, dy: -1).contains(frame))
    }

    func testFitHeightCentresTheCurrentPageAndRetainsExplicitZoom() throws {
        let (model, desk, window) = makeDesk(size: CGSize(width: 1500, height: 1180))
        defer { desk.suspend(); window.contentView = nil }
        model.setZoom(1)
        var object = WriterObject(kind: .rectangle)
        object.page = 2
        model.insertObject(object)
        let canvas = try XCTUnwrap(model.canvas)
        canvas.paginate()
        desk.update()
        let secondPage = canvas.sheets[1]
        desk.scroll.contentView.scroll(to: CGPoint(x: 0, y: secondPage.frame.minY - 50))
        desk.scroll.reflectScrolledClipView(desk.scroll.contentView)
        model.fitPage(.height)

        let frame = desk.convert(secondPage.bounds, from: secondPage)
        let viewport = desk.convert(desk.scroll.contentView.bounds, from: desk.scroll.contentView)
        XCTAssertEqual(frame.midY, viewport.midY, accuracy: 1)
        XCTAssertEqual(frame.height + 2 * WriterCanvas.pageInsets.height * model.zoom, viewport.height, accuracy: 1)

        model.setZoom(0.75)
        desk.update()
        desk.layoutSubtreeIfNeeded()
        XCTAssertEqual(desk.scroll.magnification, 0.75, accuracy: 0.001)
    }

    private func makeDesk(size: CGSize) -> (WriterModel, WriterDesk, NSWindow) {
        _ = NSApplication.shared
        let model = WriterModel()
        let desk = WriterDesk(model: model)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = desk
        desk.frame.size = size
        desk.layoutSubtreeIfNeeded()
        return (model, desk, window)
    }

    func testWrappingAppliesToNewPagesAndClearsWhenRemoved() {
        _ = NSApplication.shared
        let model = WriterModel()
        var style = WriterPageStyle()
        style.columns = 2
        model.setPageStyle(style)
        let canvas = WriterCanvas(model: model)
        defer { canvas.suspend() }
        canvas.rebuild()
        XCTAssertEqual(canvas.sheets.count, 1)

        var shape = WriterObject(kind: .rectangle)
        shape.page = 2
        shape.wrapsText = true
        model.insertObject(shape)
        canvas.paginate()
        XCTAssertEqual(canvas.sheets.count, 3)
        XCTAssertTrue(canvas.sheets[0].texts.allSatisfy { $0.textContainer?.exclusionPaths.isEmpty == true })
        XCTAssertTrue(canvas.sheets[2].texts.contains { $0.textContainer?.exclusionPaths.isEmpty == false })

        shape.wrapsText = false
        model.update(shape)
        canvas.synchronise()
        XCTAssertTrue(canvas.sheets[2].texts.allSatisfy { $0.textContainer?.exclusionPaths.isEmpty == true })
        model.deleteShape()
        canvas.paginate()
        XCTAssertEqual(canvas.sheets.count, 1)
    }
}
