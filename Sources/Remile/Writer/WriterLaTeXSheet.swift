import SwiftUI

struct WriterLaTeXSheet: View {
    @Binding var source: String
    let cancel: () -> Void
    let insert: (String) -> Void
    @Environment(\.workspaceVisualTheme) private var theme
    var body: some View {
        let tooLong = source.utf8.count > 10_000
        return VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Insert equation")
                Spacer(minLength: RemileControl.spacing)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("LaTeX source").font(RemileType.callout.weight(.semibold))
                WriterEquationEditor(source: $source, theme: theme)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(8)
                    .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: theme.controlRadius)
                            .strokeBorder(RemileStyle.ink.opacity(theme == .retro ? 0.32 : 0.15)).allowsHitTesting(false)
                    }
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            RemileActionBar {
                if tooLong {
                    Text("Equation source must be 10,000 bytes or less.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } actions: {
                Button("Cancel", role: .cancel, action: cancel)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
                Button("Insert") { insert(source) }.buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(tooLong || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.remileDialogSize(.form, height: 300).background(theme.pane).tint(RemileStyle.accent)
    }
}

/// The equation field is already in math mode. Keep its source local.
private struct WriterEquationEditor: NSViewRepresentable {
    @Binding var source: String
    let theme: WorkspaceVisualTheme

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let text = WriterEquationText(frame: scroll.contentView.bounds)
        text.isRichText = false
        text.drawsBackground = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.inlinePredictionType = .no
        text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("LaTeX source")
        scroll.documentView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? WriterEquationText else { return }
        text.completion.visualTheme = theme
        text.changed = { source = $0 }
        if !text.hasMarkedText(), text.string != source {
            text.completion.dismiss()
            text.string = source
        }
    }
}

@MainActor final class WriterEquationText: NSTextView {
    let completion = EditorCompletionPanel()
    var changed: (String) -> Void = { _ in }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { window.makeFirstResponder(self) } else { completion.dismiss() }
    }

    override func didChangeText() {
        super.didChangeText()
        changed(string)
        completion.show(in: self, tex: false, mathOnly: true)
    }

    override func setSelectedRange(_ range: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if completion.visible, range != selectedRange() { completion.dismiss() }
        super.setSelectedRange(range, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if [36, 53].contains(event.keyCode), completion.key(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !completion.key(event) { super.keyDown(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { completion.dismiss() }
        return resigned
    }
}
