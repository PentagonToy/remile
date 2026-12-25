import AppKit
import XCTest
@testable import Remile

final class TeXSyntaxTests: XCTestCase {
    func testLiteralReferenceTargetsRespectArgumentsCommentsAndEscapes() {
        let source = #"""
        \section{Methods}
        \caption{Velocity and temperature}
        \citep*[see {Table [1]}][p. 7]{smith_2020, % ignored
          García2024}
        \eqref{eq:mass_balance} and \Cref{sec:setup,fig:flame}.
        \label{eq:mass_balance}
        % \cite{commented}
        \\cite{escaped} \verb|\cite{inline_verbatim}|
        \cite{\dynamicKey} \nocite{*}
        \(u_t\) and $v_x$.
        \begin{verbatim}
        \cite{open_literal}
        """#
        let text = source as NSString
        let tokens = TeXSyntax.tokens(source, range: NSRange(location: 0, length: text.length))
        let targets = tokens.filter { $0.kind == .reference }.map { text.substring(with: $0.range) }
        XCTAssertEqual(targets, ["smith_2020", "García2024", "eq:mass_balance", "sec:setup", "fig:flame", "eq:mass_balance"])
        XCTAssertTrue(tokens.contains { $0.kind == .punctuation && text.substring(with: $0.range) == #"\("# })
        XCTAssertTrue(tokens.contains { $0.kind == .command && text.substring(with: $0.range) == #"\caption"# })
    }

    @MainActor func testNativeEditorUsesDistinctSourceColoursInAllAppearances() async throws {
        _ = NSApplication.shared
        let source = #"""
        \section{Methods}
        The mean velocity \(u_t\) follows \eqref{eq:velocity}.
        See \citep[section 2]{Smith_2024,Jones_2025}. % Check the cross-reference
        \caption{Velocity profiles across the channel}
        """#
        let appearances: [(String, NSAppearance.Name, TeXEditorTheme, WorkspaceVisualTheme)] = [
            ("retro-dark", .darkAqua, .remile, .retro),
            ("retro-light", .aqua, .remile, .retro),
            ("pop-dark", .darkAqua, .remile, .pop),
            ("pop-light", .aqua, .remile, .pop),
            ("paper", .darkAqua, .paper, .pop),
        ]
        for (name, appearance, syntax, style) in appearances {
            let editor = MarkdownEditorController()
            editor.setVisualTheme(style)
            let scroll = editor.makeView()
            let window = NSWindow(contentRect: NSRect(x: -2400, y: -2400, width: 690, height: 180),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = scroll
            defer { editor.suspend(); window.close() }
            editor.texTheme = syntax
            editor.update(source, size: 15, serif: false, document: "methods.tex")
            scroll.layoutSubtreeIfNeeded()
            let textView = try XCTUnwrap(editor.textView)
            let layout = try XCTUnwrap(textView.layoutManager)
            let text = source as NSString
            func foreground(_ value: String) -> NSColor? {
                let offset = text.range(of: value).location
                return layout.temporaryAttribute(.foregroundColor, atCharacterIndex: offset, effectiveRange: nil) as? NSColor
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while foreground("Smith_2024") == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let palette = syntax.palette(for: style)
            try XCTUnwrap(textView.effectiveAppearance).performAsCurrentDrawingAppearance {
                XCTAssertEqual(foreground("Smith_2024")?.usingColorSpace(.sRGB), palette.reference.usingColorSpace(.sRGB), name)
                XCTAssertEqual(foreground(#"\citep"#)?.usingColorSpace(.sRGB), palette.command.usingColorSpace(.sRGB), name)
                XCTAssertEqual(foreground(#"\("#)?.usingColorSpace(.sRGB), palette.punctuation.usingColorSpace(.sRGB), name)
                XCTAssertEqual(foreground("% Check the cross-reference")?.usingColorSpace(.sRGB), palette.comment.usingColorSpace(.sRGB), name)
                XCTAssertNotEqual(palette.reference.usingColorSpace(.sRGB), palette.command.usingColorSpace(.sRGB), name)
                XCTAssertNil(foreground("Velocity profiles"), name)
            }
            XCTAssertEqual(textView.string, source)
            if let folder = ProcessInfo.processInfo.environment["REMILE_TEX_COLOUR_CAPTURE"] {
                let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
                scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: folder).appendingPathComponent("source-\(name).png"))
            }
        }
    }
}
