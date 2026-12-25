import SwiftUI
import WebKit

@MainActor
final class TeXMathPreviewState: ObservableObject {
    nonisolated static let preference = "latex.equationPreview"
    struct Content: Equatable {
        let document: String
        let markup: String
        var updating = false
    }

    @Published private(set) var content: Content?
    var overlaySize: CGSize = .zero
    private var lastFormula: TeXMathEditing.Formula?
    private var lastDocument: String?
    private var task: Task<Void, Never>?

    func schedule(in view: NSTextView, document: String, checkpoint: TeXMathEditing.Checkpoints.Ticket? = nil) {
        task?.cancel()
        task = Task { @MainActor [weak self, weak view] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, let view, view.window?.firstResponder === view, !view.hasMarkedText() else {
                self?.clear()
                return
            }
            let source = view.string, selection = view.selectedRange()
            let previous = self.lastDocument == document ? self.lastFormula : nil
            let scan = Task.detached(priority: .userInitiated) { () -> (TeXMathEditing.Formula?, String?) in
                guard var formula = TeXMathEditing.formula(source, selection: selection, checkpoint: checkpoint) else { return (nil, nil) }
                formula.highlightOffset = nil
                guard formula != previous, !Task.isCancelled else { return (formula, nil) }
                let markup = try? MathMarkup.render(formula.source, display: formula.display)
                return (formula, markup)
            }
            let (formula, markup) = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            guard !Task.isCancelled, view.window?.firstResponder === view, !view.hasMarkedText() else { return }
            guard let formula else { self.clear(); return }
            if previous == formula { return }
            self.lastFormula = formula
            self.lastDocument = document
            var next = markup.map { Content(document: document, markup: $0) }
            if next == nil, previous?.start == formula.start {
                next = self.content
                next?.updating = true
            }
            if self.content != next { self.content = next }
        }
    }

    func clear() {
        task?.cancel()
        task = nil
        lastFormula = nil
        lastDocument = nil
        overlaySize = .zero
        if content != nil { content = nil }
    }
}

struct TeXMathPreviewStrip: View {
    @ObservedObject var state: TeXMathPreviewState
    let document: String
    let paper: Bool
    let lineNumbers: Bool
    let availableHeight: CGFloat
    let revealCaret: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    private static let cardWidth: CGFloat = 460
    private static let cardHeight: CGFloat = 120
    private static let minimumHeight: CGFloat = 44
    private static let previewShare: CGFloat = 0.45
    static let bottomInset: CGFloat = 10

    var body: some View {
        if let content = state.content, content.document == document {
            let maximumHeight = floor(availableHeight * Self.previewShare)
            let height = max(Self.minimumHeight, min(Self.cardHeight, maximumHeight))
            let dark = !paper && scheme == .dark
            GeometryReader { geometry in
                let width = min(Self.cardWidth, max(0, geometry.size.width - 24))
                card(content, dark: dark)
                    .frame(width: width, height: height)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        state.overlaySize = size
                        if state.content?.document == document { revealCaret() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.leading, lineNumbers ? EditorLineRuler.gutterWidth : 0)
            .frame(height: height)
            .padding(.bottom, Self.bottomInset)
            .onDisappear { state.overlaySize = .zero }
        }
    }

    private func card(_ content: TeXMathPreviewState.Content, dark: Bool) -> some View {
        let background = dark ? RemileStyle.slate : RemileStyle.paper
        let shape = RoundedRectangle(cornerRadius: RemileRadius.card)
        return TeXMathWebView(markup: content.markup, dark: dark, background: background)
            .opacity(content.updating ? 0.45 : 1)
            .background(Color(nsColor: background), in: shape)
            .clipShape(shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(RemileStyle.divider(contrast), lineWidth: 1 / max(1, displayScale))
                }
            }
            .shadow(color: .black.opacity(dark ? 0.20 : 0.12), radius: 11, y: 4)
            .accessibilityLabel(content.updating ? "Previous equation preview" : "Equation preview")
    }
}

private struct TeXMathWebView: NSViewRepresentable {
    let markup: String
    let dark: Bool
    let background: NSColor

    final class Coordinator: NSObject, WKNavigationDelegate {
        var markup: String?
        var dark = false
        var background: NSColor?
        var navigation: WKNavigation?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let navigation, navigation === self.navigation else { return }
            self.navigation = nil
            webView.alphaValue = 1
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.addUserScript(WKUserScript(source: """
        const viewport = document.getElementById('viewport');
        const frame = document.getElementById('equation');
        const equation = document.querySelector('math');
        if (equation) {
            const inset = 14;
            const { width, height } = equation.getBoundingClientRect();
            const fit = () => {
                if (!width || !height) return;
                const scale = Math.max(0.8, Math.min(1, (viewport.clientWidth - 2 * inset) / width,
                                                         (viewport.clientHeight - 2 * inset) / height));
                frame.style.width = `${Math.ceil(width * scale)}px`;
                frame.style.height = `${Math.ceil(height * scale)}px`;
                equation.style.transform = `scale(${scale})`;
            };
            addEventListener('resize', fit);
            fit();
        }
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let web = PreviewWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.alphaValue = 0
        web.setAccessibilityLabel("Equation preview")
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.markup != markup || coordinator.dark != dark || coordinator.background != background else { return }
        coordinator.markup = markup
        coordinator.dark = dark
        coordinator.background = background
        let ink = RemileStyle.text(dark: dark)
        let html = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>
        \(RemileScrollbars.webStyle(dark: dark))
        :root { color-scheme: \(dark ? "dark" : "light"); }
        body { margin: 0; background: \(Self.css(background)); color: \(Self.css(ink)); }
        #viewport { position: fixed; inset: 0; overflow: auto; }
        #stage { box-sizing: border-box; display: grid; place-items: center;
                 min-width: 100%; min-height: 100%; width: max-content; padding: 14px; }
        #equation { position: relative; overflow: clip; }
        math { position: absolute; inset: 0 auto auto 0; transform-origin: top left;
               font-size: 23px; width: max-content; margin: 0; }
        \(MathMarkup.presentationStyle)
        \(MathMarkup.accentColorStyle(Self.css(ink)))
        </style><div id="viewport"><div id="stage"><div id="equation">\(markup)</div></div></div>
        """
        web.underPageBackgroundColor = background
        coordinator.navigation = web.loadHTMLString(html, baseURL: nil)
    }

    private final class PreviewWebView: WKWebView {
        override var acceptsFirstResponder: Bool { false }
    }

    private static func css(_ colour: NSColor) -> String {
        let rgb = colour.usingColorSpace(.sRGB) ?? colour
        return "rgb(\(Int((255 * rgb.redComponent).rounded())), \(Int((255 * rgb.greenComponent).rounded())), \(Int((255 * rgb.blueComponent).rounded())))"
    }
}
