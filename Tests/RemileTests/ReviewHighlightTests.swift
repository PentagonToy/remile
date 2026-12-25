import AppKit
import XCTest
@testable import Remile

final class ReviewHighlightTests: XCTestCase {
    @MainActor func testDeletionMarksOnlyItsMissingTextPositionAndInsertionKeepsItsExactRange() throws {
        _ = NSApplication.shared
        let controller = MarkdownEditorController(); controller.texTheme = .remile
        let scroll = controller.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = scroll; window.orderFront(nil)
        defer { window.orderOut(nil) }
        let source = "where $c(x,t)$ is the concentration.\nAdded sentence.\n"
        controller.update(source, size: 17, serif: false, document: "fixture")
        let view = try XCTUnwrap(controller.textView as? MarkdownSourceTextView)
        let layout = try XCTUnwrap(view.layoutManager)
        let added = (source as NSString).range(of: "Added sentence.")
        XCTAssertTrue(controller.reveal(range: added, select: false))
        XCTAssertNotNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: added.location, effectiveRange: nil))
        XCTAssertNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: 8, effectiveRange: nil))
        XCTAssertTrue(controller.reveal(range: NSRange(location: 6, length: 0), select: false, deletion: true))
        XCTAssertEqual(view.reviewDeletionOffset, 6)
        for index in 0..<(source as NSString).length {
            XCTAssertNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil), "Deletion must not colour the paragraph or maths")
        }
        XCTAssertEqual(view.string, source)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertFalse(view.undoManager?.canUndo ?? false)
        scroll.layoutSubtreeIfNeeded(); view.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.visibleRect))
        view.cacheDisplay(in: view.visibleRect, to: bitmap)
        var redPixels = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                if let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   colour.redComponent > colour.greenComponent + 0.2,
                   colour.redComponent > colour.blueComponent + 0.2 { redPixels += 1 }
            }
        }
        XCTAssertGreaterThan(redPixels, 2, "The deletion point must actually paint a red marker")
        view.sourceInteraction()
        XCTAssertNil(view.reviewDeletionOffset)
        XCTAssertTrue(controller.reveal(range: NSRange(location: (source as NSString).length, length: 0), select: false, deletion: true))
        XCTAssertEqual(view.reviewDeletionOffset, (source as NSString).length)
    }

    @MainActor func testSyntaxAndEditColoursKeepUpWithContinuousScrolling() async throws {
        _ = NSApplication.shared
        let controller = MarkdownEditorController()
        controller.texTheme = .paper
        let scroll = controller.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = scroll
        defer { window.orderOut(nil) }

        let line = #"\section{Unchanged} This has edited text, $m^2$, and a % comment."# + "\n"
        let source = String(repeating: line, count: 260)
        let lineLength = line.utf16.count
        let edit = (line as NSString).range(of: "edited text")
        let rows = [0, 60, 120, 180, 240, 120, 60, 0]
        controller.externalRanges = rows.map { NSRange(location: $0 * lineLength + edit.location, length: edit.length) }
        controller.showExternalEdits = true
        controller.update(source, size: 17, serif: false, document: "scroll.tex")
        window.orderFront(nil)
        scroll.layoutSubtreeIfNeeded()

        let view = try XCTUnwrap(controller.textView)
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layout.ensureLayout(for: container)
        let palette = TeXEditorTheme.paper.palette(for: .retro)
        func colour(at index: Int) -> NSColor? {
            layout.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        }

        for row in rows {
            let start = row * lineLength
            let glyph = layout.glyphIndexForCharacter(at: start)
            let y = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + view.textContainerOrigin.y
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y - 6)))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(16))
            XCTAssertEqual(colour(at: start), palette.command, "Visible command on row \(row)")
            XCTAssertEqual(colour(at: start + edit.location), palette.externalEdit, "Visible edit on row \(row)")
            if row > 60 { XCTAssertNil(colour(at: 0), "Styling should leave the offscreen buffer") }
            if row == 120 {
                controller.showExternalEdits = false
                try await Task.sleep(for: .milliseconds(16))
                XCTAssertNil(colour(at: start + edit.location))
                XCTAssertEqual(colour(at: start), palette.command)
                controller.showExternalEdits = true
            }
        }
        XCTAssertEqual(view.string, source)
        XCTAssertFalse(view.undoManager?.canUndo ?? false)

        if let directory = ProcessInfo.processInfo.environment["REMILE_EDITOR_COLOUR_CAPTURE"] {
            let folder = URL(fileURLWithPath: directory)
            let sample = #"""
            \section{Methodology}
            We define $m_{\mathrm{ref}}$ below.

            \begin{align}
                m &= \rho V
            \end{align}
            % Use the local density.
            This sentence was edited.
            """#
            controller.externalRanges = [(sample as NSString).range(of: "sentence was edited")]
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                controller.texTheme = .remile
                controller.update(sample, size: 17, serif: false, document: "palette.tex")
                try await Task.sleep(for: .milliseconds(16))
                scroll.layoutSubtreeIfNeeded()
                let rect = view.visibleRect
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
                view.cacheDisplay(in: rect, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("source-colours-\(name).png"))
            }
        }
    }

    @MainActor func testLightSourceColoursHaveContrastOnBothCanvases() throws {
        func luminance(_ colour: NSColor) throws -> CGFloat {
            let rgb = try XCTUnwrap(colour.usingColorSpace(.sRGB))
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }

        let palettes = [TeXEditorTheme.remile.palette(for: .retro), TeXEditorTheme.paper.palette(for: .retro)]
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        var contrasts: [CGFloat] = []
        var resolutionError: Error?
        appearance.performAsCurrentDrawingAppearance {
            do {
                for palette in palettes {
                    let background = try luminance(palette.background)
                    for colour in [palette.ink, palette.command, palette.punctuation, palette.comment, palette.externalEdit] {
                        contrasts.append(try (background + 0.05) / (luminance(colour) + 0.05))
                    }
                }
            } catch { resolutionError = error }
        }
        if let resolutionError { throw resolutionError }
        XCTAssertEqual(contrasts.count, 10)
        for contrast in contrasts { XCTAssertGreaterThanOrEqual(contrast, 4.5) }
    }

}
