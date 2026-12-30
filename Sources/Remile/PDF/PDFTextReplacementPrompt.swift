import SwiftUI

struct PDFTextReplacementPrompt: View {
    let session: PDFSession
    let context: PDFSelectionContext
    let width: CGFloat
    let close: () -> Void
    @State private var replacement: String
    @State private var prepared: PDFSession.PreparedTextEdit?
    @State private var preparationError: String?
    @State private var editError: String?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool
    @Environment(\.workspaceVisualTheme) private var theme

    init(session: PDFSession, context: PDFSelectionContext, width: CGFloat, close: @escaping () -> Void) {
        self.session = session
        self.context = context
        self.width = width
        self.close = close
        _replacement = State(initialValue: context.text)
    }

    var body: some View {
        Group {
            if let prepared { form(prepared) }
            else { preparation }
        }
        .task {
            do {
                prepared = try await session.prepareTextEdit(selection: context.selection, in: context.document)
            } catch is CancellationError {
            } catch {
                preparationError = error.localizedDescription
            }
        }
        .onDisappear { work?.cancel() }
    }

    private var preparation: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            RemileDialogTitle("Replace Text")
            if let preparationError {
                Text(preparationError).foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            } else {
                PreferenceProgress("Checking selection…")
            }
            HStack {
                Spacer()
                Button(preparationError == nil ? "Cancel" : "Done", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18).frame(width: RemileDialogSize.form.width(in: width))
        .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
        .buttonStyle(RemileActionStyle())
    }

    private func form(_ prepared: PDFSession.PreparedTextEdit) -> some View {
        let action = work != nil ? "Applying…" : replacement.isEmpty ? "Remove Text" : "Replace"
        return RemilePrompt(title: "Replace Text", actionTitle: action,
                            availableWidth: width, size: .form, destructive: replacement.isEmpty, canConfirm: work == nil && replacement != context.text,
                            cancel: close, confirm: { apply(prepared) }) {
            TextField("Replacement text", text: $replacement)
                .modifier(PreferenceFieldStyle(focused: focused))
                .focused($focused)
                .disabled(work != nil)
            if let editError {
                Text(editError).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { focused = true }
        .onChange(of: replacement) { _, _ in editError = nil }
    }

    private func apply(_ prepared: PDFSession.PreparedTextEdit) {
        guard work == nil, replacement != context.text else { return }
        let text = replacement
        work = Task {
            defer { work = nil }
            do {
                try await session.replaceText(text, with: prepared)
                close()
            } catch is CancellationError {
            } catch PDFTextReplacement.Failure.changed {
                self.prepared = nil
                preparationError = "The PDF changed. Select the text again."
            } catch {
                self.editError = error.localizedDescription
                focused = true
            }
        }
    }
}
