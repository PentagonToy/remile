import XCTest
import CoreText
import PDFKit
import SwiftUI
@testable import Remile

@MainActor final class PDFPageActionTests: XCTestCase {
    private func document() -> PDFDocument {
        let document = PDFDocument()
        for size in [NSSize(width: 634, height: 833), NSSize(width: 504, height: 720), NSSize(width: 504, height: 720)] {
            let image = NSImage(size: size)
            image.lockFocus(); NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill(); image.unlockFocus()
            document.insert(PDFPage(image: image)!, at: document.pageCount)
        }
        return document
    }
    func testPageDragPreservesDocumentOrderAndRejectsDuplicateAndStaleTokens() throws {
        _ = NSApplication.shared
        let session = PDFSession()
        session.load(try XCTUnwrap(document().dataRepresentation()))
        let pdf = try XCTUnwrap(session.document)
        let pages = PDFPageAssembly.pages(pdf)
        let ids = pages.map(session.pageDragToken)
        session.arrangePages(tokens: [ids[2], ids[1]], before: pages[0])
        let moved = [pages[1], pages[2], pages[0]]
        XCTAssertTrue(PDFPageAssembly.pages(pdf).elementsEqual(moved, by: { $0 === $1 }))
        session.arrangePages(tokens: [ids[2]], before: nil)
        XCTAssertNotNil(session.editingError)
        session.dismissEditingError()
        let token = session.pageDragToken(pages[1])
        session.arrangePages(tokens: [token, token], before: nil)
        XCTAssertNotNil(session.editingError)
        XCTAssertTrue(PDFPageAssembly.pages(pdf).elementsEqual(moved, by: { $0 === $1 }))
    }

    func testPDFCanvasCannotBeReusedWithADocumentOrWhileMounted() {
        _ = NSApplication.shared
        let reuse = PDFCanvasReuse<PDFView>()
        let view = reuse.take { PDFView() }
        view.document = document()
        reuse.store(view)
        XCTAssertFalse(reuse.take { PDFView() } === view)

        view.document = nil
        let parent = NSView()
        parent.addSubview(view)
        reuse.store(view)
        XCTAssertFalse(reuse.take { PDFView() } === view)

        view.removeFromSuperview()
        let reused = reuse.take { PDFView() }
        XCTAssertTrue(reused === view)
        XCTAssertNil(reused.document)
        XCTAssertFalse(reuse.take { PDFView() } === reused)
    }
    func testFitIsOneShotAndUsesCurrentPage() {
        _ = NSApplication.shared
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800))
        view.displayMode = .singlePageContinuous; view.document = document()
        let zoom = ReaderZoom(); zoom.attach(view)
        let coverScale = view.scaleFactor
        view.go(to: view.document!.page(at: 1)!)
        zoom.completePendingFit(in: view)
        XCTAssertEqual(view.scaleFactor, coverScale, accuracy: 0.001)
        view.setFrameSize(NSSize(width: 700, height: 500))
        zoom.completePendingFit(in: view)
        XCTAssertEqual(view.scaleFactor, coverScale, accuracy: 0.001)
        zoom.fit(.page)
        XCTAssertFalse(view.autoScales)
        XCTAssertNotEqual(view.scaleFactor, coverScale)
        let page = view.currentPage!
        let rectangle = view.convert(page.bounds(for: view.displayBox), from: page)
        XCTAssertLessThanOrEqual(rectangle.height, view.bounds.height + 1)
        XCTAssertGreaterThanOrEqual(rectangle.minY, -1)
        XCTAssertLessThanOrEqual(rectangle.maxY, view.bounds.maxY + 1)
        let clip = view.documentView!.enclosingScrollView!.contentView
        let visible = view.convert(clip.bounds, from: clip)
        XCTAssertEqual(rectangle.midY, visible.midY, accuracy: 2)
    }
    func testFitWidthIncludesBothPages() {
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800))
        view.displayMode = .twoUpContinuous; view.displaysAsBook = false; view.document = document()
        let zoom = ReaderZoom(); zoom.attach(view); zoom.fit(.width)
        let first = view.convert(view.document!.page(at: 0)!.bounds(for: view.displayBox), from: view.document!.page(at: 0)!)
        let second = view.convert(view.document!.page(at: 1)!.bounds(for: view.displayBox), from: view.document!.page(at: 1)!)
        XCTAssertLessThanOrEqual(first.union(second).width, view.bounds.width + 1)
        let fittedScale = view.scaleFactor
        zoom.change(1.8)
        zoom.fit(.width)
        XCTAssertEqual(view.scaleFactor, fittedScale, accuracy: 0.01)
    }
    func testFitCentresTheReadingSpreadWhenSwitchingPageLayouts() async throws {
        _ = NSApplication.shared
        let document = document()
        document.insert(try XCTUnwrap(document.page(at: 2)?.copy() as? PDFPage), at: 3)
        let third = try XCTUnwrap(document.page(at: 2))
        let fourth = try XCTUnwrap(document.page(at: 3))
        for width: CGFloat in [840, 1400] {
            for scrollerStyle: NSScroller.Style in [.overlay, .legacy] {
                let view = PDFView(frame: CGRect(x: 0, y: 0, width: width, height: 700))
                view.displayMode = .singlePageContinuous
                view.document = document
                let zoom = ReaderZoom()
                zoom.attach(view)
                let scroll = try XCTUnwrap(view.documentView?.enclosingScrollView)
                scroll.scrollerStyle = scrollerStyle
                view.go(to: fourth)
                zoom.fit()

                zoom.setPageLayout(.twoUpContinuous, in: view, page: fourth)
                try await Task.sleep(for: .milliseconds(50))
                let clip = try XCTUnwrap(view.documentView?.enclosingScrollView?.contentView)
                let visible = view.convert(clip.bounds, from: clip)
                let spread = view.convert(third.bounds(for: view.displayBox), from: third)
                    .union(view.convert(fourth.bounds(for: view.displayBox), from: fourth))
                XCTAssertTrue(visible.insetBy(dx: -1, dy: -1).contains(spread))
                XCTAssertEqual(spread.midX, visible.midX, accuracy: 1)
                XCTAssertEqual(spread.midY, visible.midY, accuracy: 1)
                XCTAssertEqual(min(visible.height - spread.height, visible.width - spread.width), 0, accuracy: 1)

                zoom.setPageLayout(.singlePageContinuous, in: view, page: fourth)
                let singleClip = try XCTUnwrap(view.documentView?.enclosingScrollView?.contentView)
                let singleViewport = view.convert(singleClip.bounds, from: singleClip)
                let paper = view.convert(fourth.bounds(for: view.displayBox), from: fourth)
                XCTAssertEqual(paper.height, singleViewport.height, accuracy: 1)
                XCTAssertEqual(paper.midY, singleViewport.midY, accuracy: 1)
                zoom.change(1.25)
                zoom.setPageLayout(.twoUpContinuous, in: view, page: fourth)
                XCTAssertEqual(view.scaleFactor, 1.25, accuracy: 0.001)
            }
        }
    }
    func testFitHeightUsesAvailableHeightInANarrowViewport() {
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 400, height: 800))
        view.document = document()
        let zoom = ReaderZoom(); zoom.attach(view)
        let initial = view.scaleFactor
        zoom.fit(.height)
        XCTAssertGreaterThan(view.scaleFactor, initial)
        let page = view.currentPage!
        let rect = view.convert(page.bounds(for: view.displayBox), from: page)
        XCTAssertGreaterThan(rect.width, view.bounds.width)
        XCTAssertLessThanOrEqual(rect.height, view.bounds.height + 1)
    }
    func testDefaultFitKeepsPagesVisibleInPortraitAndLandscapeViewports() throws {
        _ = NSApplication.shared
        for size in [NSSize(width: 400, height: 1200), NSSize(width: 1200, height: 600)] {
            for rotation in [0, 90] {
                for twoUp in [false, true] {
                    let view = PDFView(frame: NSRect(origin: .zero, size: size))
                    let doc = document()
                    doc.removePage(at: 2)
                    if !twoUp { doc.removePage(at: 1) }
                    doc.page(at: 0)!.rotation = rotation
                    view.displayMode = twoUp ? .twoUpContinuous : .singlePageContinuous
                    view.displaysAsBook = false; view.document = doc
                    let zoom = ReaderZoom(); zoom.attach(view); zoom.change(1.5)
                    zoom.fit()
                    let clip = try XCTUnwrap(view.documentView?.enclosingScrollView?.contentView)
                    let visible = view.convert(clip.bounds, from: clip)
                    let spread = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.reduce(CGRect.null) {
                        $0.union(view.convert($1.bounds(for: view.displayBox), from: $1))
                    }
                    XCTAssertTrue(visible.insetBy(dx: -1, dy: -1).contains(spread),
                                  "Viewport \(size), rotation \(rotation), twoUp \(twoUp), visible \(visible), pages \(spread)")
                    XCTAssertFalse(view.autoScales)
                }
            }
        }
    }
    func testFixedZoomSurvivesViewReplacement() {
        let doc = document()
        let first = PDFView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800)); first.document = doc
        let zoom = ReaderZoom(); zoom.attach(first)
        let scale = first.scaleFactor
        let next = PDFView(frame: NSRect(x: 0, y: 0, width: 650, height: 500)); next.document = doc
        zoom.attach(next)
        XCTAssertEqual(next.scaleFactor, scale, accuracy: 0.001)
        XCTAssertFalse(next.autoScales)
    }
    func testInitialFitWaitsForViewportThenStops() {
        let view = PDFView(frame: .zero); view.document = document()
        let zoom = ReaderZoom(); zoom.attach(view)
        view.setFrameSize(NSSize(width: 800, height: 600))
        zoom.completePendingFit(in: view)
        let scale = view.scaleFactor
        XCTAssertGreaterThan(scale, 0.1); XCTAssertLessThan(scale, 1)
        view.setFrameSize(NSSize(width: 1000, height: 800))
        zoom.completePendingFit(in: view)
        XCTAssertEqual(view.scaleFactor, scale, accuracy: 0.001)
    }
    func testInitialFitCompletesWhenTheDocumentArrivesAfterLayout() {
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let zoom = ReaderZoom(); zoom.attach(view)
        view.document = document()
        zoom.completePendingFit(in: view)
        XCTAssertFalse(view.autoScales)
        XCTAssertLessThan(view.scaleFactor, 1)
        let scale = view.scaleFactor
        view.setFrameSize(NSSize(width: 950, height: 750))
        zoom.completePendingFit(in: view)
        XCTAssertEqual(view.scaleFactor, scale, accuracy: 0.001)
    }
    func testTeXPreviewCoalescesPageNotificationsAndReadsTheLatestPage() async throws {
        final class CountingView: PDFView {
            var visible: PDFPage?
            var reads = 0
            override func page(for point: NSPoint, nearest: Bool) -> PDFPage? {
                reads += 1
                return visible ?? super.page(for: point, nearest: nearest)
            }
        }
        let view = CountingView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        let pdf = PDFDocument()
        for i in 0..<300 { pdf.insert(PDFPage(), at: i) }
        view.document = pdf
        let controller = TeXPDFController()
        controller.attach(view)
        defer { controller.detach() }
        view.reads = 0
        for i in 0..<300 {
            view.visible = pdf.page(at: i)
            NotificationCenter.default.post(name: .PDFViewPageChanged, object: view)
        }
        for _ in 0..<100 where controller.page != 300 { await Task.yield() }
        XCTAssertEqual(controller.page, 300)
        XCTAssertEqual(view.reads, 1)
    }

    func testTeXPreviewReplacementKeepsPageAndReadingPosition() throws {
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 760, height: 510))
        view.displayMode = .singlePageContinuous
        let original = document()
        view.document = original
        let zoom = ReaderZoom(); zoom.attach(view); zoom.change(1.25)
        let second = try XCTUnwrap(original.page(at: 1))
        view.go(to: PDFDestination(page: second, at: CGPoint(x: 0, y: 370)))
        let position = try XCTUnwrap(view.currentDestination)

        let rebuilt = document()
        TeXPDFPreview(document: rebuilt, zoom: zoom, controller: TeXPDFController(), jump: nil).updateDocument(in: view)
        let restored = try XCTUnwrap(view.currentDestination)
        XCTAssertTrue(restored.page === rebuilt.page(at: 1))
        XCTAssertEqual(restored.point.y, position.point.y, accuracy: 2)
        XCTAssertEqual(view.scaleFactor, 1.25, accuracy: 0.001)
    }
    func testTeXSyncCentersPDFTextAcrossPagesAndFallsBackToLine() async throws {
        _ = NSApplication.shared
        let bytes = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: bytes)!, mediaBox: &box, nil)!
        let phrase = "Mapping a phrase onto a PDF page"
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 70, y: 680)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: phrase, attributes: [.font: NSFont.systemFont(ofSize: 18)]))
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: bytes as Data))
        let page = try XCTUnwrap(document.page(at: 1))
        let controller = TeXPDFController()
        let view = TeXPreviewPDFView(frame: NSRect(x: 40, y: 40, width: 520, height: 600))
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.navigation = controller
        controller.attach(view)
        controller.show(.init(location: .init(page: 2, x: 70, y: 112)))
        view.document = document

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        window.orderBack(nil)
        defer { controller.detach(); window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        view.layoutDocumentView()
        view.layout()

        let clip = try XCTUnwrap(view.documentView?.enclosingScrollView?.contentView)
        let word = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 7)))
        let target = word.bounds(for: page)
        func distanceFromCenter() -> CGFloat {
            abs(clip.convert(view.convert(target, from: page), from: view).midY - clip.bounds.midY)
        }
        if AnimationPolicy.enabled() {
            let start = clip.bounds.minY
            XCTAssertGreaterThan(distanceFromCenter(), 10)
            let firstFrame = ContinuousClock.now + .seconds(3)
            while clip.bounds.minY == start, ContinuousClock.now < firstFrame {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNotEqual(clip.bounds.minY, start)
            XCTAssertGreaterThan(distanceFromCenter(), 10)
        }
        let settle = ContinuousClock.now + .seconds(3)
        while (distanceFromCenter() > 2 || controller.page != 2), ContinuousClock.now < settle {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThanOrEqual(distanceFromCenter(), 2)
        let midpoint = view.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), from: clip)
        XCTAssertTrue(view.page(for: midpoint, nearest: false) === page)
        XCTAssertEqual(controller.page, 2)
        XCTAssertEqual(view.highlightedSelections?.first?.string, phrase)
        controller.show(.init(location: .init(page: 2, x: target.midX, y: box.maxY - target.midY,
                                              hint: .init(text: phrase, offset: 0))))
        XCTAssertEqual(view.highlightedSelections?.first?.string, "Mapping")
        let beforeTurning = clip.bounds.minY
        view.changePage(forward: false)
        if AnimationPolicy.enabled() { XCTAssertEqual(clip.bounds.minY, beforeTurning) }
        for _ in 0..<100 where controller.page != 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.page, 1)
    }

    func testTeXPreviewRestoresReadingPositionAfterChangingPanes() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 760, height: 510)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let controller = TeXPDFController()
        let original = TeXPreviewPDFView(frame: frame)
        original.navigation = controller
        original.displayMode = .singlePageContinuous
        original.autoScales = true
        window.contentView = original
        original.document = document()
        controller.attach(original)
        window.orderBack(nil)
        defer { controller.detach(); window.close() }
        original.layoutDocumentView()
        controller.go(2)
        for _ in 0..<100 where controller.page != 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.page, 2)
        controller.detach()

        let reopened = TeXPreviewPDFView(frame: frame)
        reopened.navigation = controller
        reopened.displayMode = .singlePageContinuous
        reopened.autoScales = true
        window.contentView = reopened
        reopened.document = original.document
        controller.attach(reopened)
        reopened.layoutDocumentView()
        controller.showPendingJump()
        for _ in 0..<100 where controller.page != 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.page, 2)
    }
    func testFitUsesRotatedPageGeometry() {
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        let doc = document(); doc.page(at: 0)!.rotation = 90; view.document = doc
        let zoom = ReaderZoom(); zoom.attach(view)
        let page = view.currentPage!, rect = view.convert(page.bounds(for: view.displayBox), from: page)
        XCTAssertLessThanOrEqual(rect.width, view.bounds.width + 1)
        XCTAssertLessThanOrEqual(rect.height, view.bounds.height + 1)
    }
    func testDeletePagesAndUndo() {
        let session = PDFSession(); session.load(document().dataRepresentation()!)
        let undo = UndoManager(); undo.groupsByEvent = false; session.undoManager = undo
        let document = session.document!, selected = document.page(at: 1)!
        session.selectOverviewPage(selected); session.selectedOverviewPages = [ObjectIdentifier(selected)]
        undo.beginUndoGrouping(); session.deleteOverviewPages(); undo.endUndoGrouping()
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(document.pageCount, 3)
        undo.redo()
        XCTAssertEqual(document.pageCount, 2)
    }
    func testThumbnailMenuTargetsRightClickedPage() async throws {
        let session = PDFSession(); session.load(document().dataRepresentation()!)
        let host = NSHostingView(rootView: PDFThumbnailOverview(session: session, keepsThumbnails: true))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600); host.layoutSubtreeIfNeeded()
        func collection(in view: NSView) -> PageCollectionView? {
            if let found = view as? PageCollectionView { return found }
            for child in view.subviews { if let found = collection(in: child) { return found } }
            return nil
        }
        let collection = try XCTUnwrap(collection(in: host))
        let coordinator = try XCTUnwrap(collection.actions)
        for _ in 0..<50 where coordinator.updating { try await Task.sleep(for: .milliseconds(10)) }
        let page = session.document!.page(at: 1)!
        let menu = try XCTUnwrap(coordinator.menu(at: 1))
        let item = try XCTUnwrap(menu.item(withTitle: "Delete Page"))
        XCTAssertTrue(item.isEnabled); XCTAssertFalse(menu.autoenablesItems)
        XCTAssertEqual(session.selectedOverviewPages, [ObjectIdentifier(page)])
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(session.document!.pageCount, 2)
    }

    func testNotesAndHighlightsPublishInPageBatches() async throws {
        let source = document()
        for index in 0..<source.pageCount {
            let page = try XCTUnwrap(source.page(at: index))
            for mark in 0..<12 {
                let bounds = CGRect(x: 40, y: 40 + mark * 24, width: 20, height: 16)
                page.addAnnotation(PDFNotes.make(text: "Note \(index)-\(mark)", author: "Fixture", bounds: bounds))
                let highlight = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                page.addAnnotation(highlight)
            }
        }
        let session = PDFSession()
        session.load(try XCTUnwrap(source.dataRepresentation()))
        var noteCounts: [Int] = []
        var highlightCounts: [Int] = []
        let notes = session.$comments.sink { noteCounts.append($0.count) }
        let highlights = session.$highlights.sink { highlightCounts.append($0.count) }
        defer { notes.cancel(); highlights.cancel(); session.stop() }
        session.loadComments()
        for _ in 0..<100 where session.loadingComments { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.loadingComments)
        XCTAssertEqual(noteCounts.filter { $0 > 0 }, [12, 36])
        XCTAssertEqual(highlightCounts.filter { $0 > 0 }, [12, 36])
        let pageNumbers = [1, 2, 3].flatMap { Array(repeating: $0, count: 12) }
        XCTAssertEqual(session.comments.map(\.pageNumber), pageNumbers)
        XCTAssertEqual(session.highlights.map(\.pageNumber), pageNumbers)
        session.suspendCommentScan()
        XCTAssertEqual(session.comments.map(\.pageNumber), pageNumbers, "A finished scan remains available on reopen")

        let reopened = PDFSession()
        reopened.load(try XCTUnwrap(source.dataRepresentation()))
        reopened.loadComments()
        XCTAssertTrue(reopened.loadingComments)
        reopened.suspendCommentScan()
        await Task.yield()
        XCTAssertFalse(reopened.loadingComments)
        XCTAssertTrue(reopened.comments.isEmpty && reopened.highlights.isEmpty)
        reopened.loadComments()
        for _ in 0..<100 where reopened.loadingComments { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(reopened.loadingComments)
        XCTAssertEqual(reopened.comments.map(\.pageNumber), pageNumbers)
        XCTAssertEqual(reopened.highlights.map(\.pageNumber), pageNumbers)
    }

    func testSearchPublishesFirstMatchAndBatchesThroughLimit() async throws {
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let writer = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        for page in 0..<30 {
            writer.beginPDFPage(nil)
            for line in 0..<20 {
                let word = page < 25 ? "needle Exact" : "needle"
                let text = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                writer.textPosition = CGPoint(x: 42, y: 730 - line * 24)
                CTLineDraw(CTLineCreateWithAttributedString(text), writer)
            }
            writer.endPDFPage()
        }
        writer.closePDF()
        let session = PDFSession()
        session.load(data as Data)
        var updates: [Int] = []
        let observation = session.$matches.sink { updates.append($0.count) }
        defer { observation.cancel(); session.stop() }

        session.query = "  NEEDLE  "
        session.search()
        session.moveSearchMatch(1)
        session.moveSearchMatch(1)
        for _ in 0..<250 where session.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.searching)
        XCTAssertTrue(session.resultLimitReached)
        XCTAssertEqual(session.matches.count, 500)
        XCTAssertEqual(session.matches.map(\.page), (1...25).flatMap { Array(repeating: $0, count: 20) })
        XCTAssertEqual(updates.filter { $0 > 0 }.first, 1)
        XCTAssertEqual(updates.filter { $0 > 0 }.count, 33)
        let first = try XCTUnwrap(session.matches.first)
        XCTAssertEqual(session.searchMatchID, session.matches.dropFirst().first?.id, "Two quick commands advance to the second result")
        session.moveSearchMatch(-1)
        XCTAssertEqual(session.searchMatchID, first.id)
        session.moveSearchMatch(1)
        XCTAssertEqual(session.searchMatchID, session.matches.dropFirst().first?.id)
        session.moveSearchMatch(-1)
        XCTAssertEqual(session.searchMatchID, first.id)
        let excerpt = session.excerpt(for: first)
        XCTAssertEqual(String(excerpt.characters).trimmingCharacters(in: .whitespacesAndNewlines), "needle Exact")
        let marked = excerpt.runs.filter { $0.swiftUI.backgroundColor != nil }
        XCTAssertEqual(marked.map { String(excerpt[$0.range].characters) }, ["needle"])
        let second = try XCTUnwrap(session.matches.dropFirst().first)
        XCTAssertEqual(excerpt, session.excerpt(for: second))
        let firstPage = try XCTUnwrap(first.selection.pages.first)
        XCTAssertNotEqual(first.selection.bounds(for: firstPage), second.selection.bounds(for: firstPage))

        session.caseSensitive = true
        session.query = "Exact"
        session.search()
        for _ in 0..<250 where session.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.searching)
        XCTAssertFalse(session.resultLimitReached)
        XCTAssertEqual(session.matches.count, 500)
        XCTAssertTrue(session.matches.allSatisfy { $0.selection.string == "Exact" })
        let updated = session.excerpt(for: try XCTUnwrap(session.matches.first))
        XCTAssertEqual(updated.runs.filter { $0.swiftUI.backgroundColor != nil }.map { String(updated[$0.range].characters) }, ["Exact"])
    }
    func testCannotDeleteEveryPage() {
        let session = PDFSession(); session.load(document().dataRepresentation()!)
        session.selectedOverviewPages = Set((0..<session.document!.pageCount).map { ObjectIdentifier(session.document!.page(at: $0)!) })
        session.deleteOverviewPages()
        XCTAssertEqual(session.document!.pageCount, 3)
        XCTAssertNotNil(session.editingError)
    }
}
