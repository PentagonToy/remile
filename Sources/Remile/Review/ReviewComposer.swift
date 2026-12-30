import SwiftUI

/// The caller owns the draft and the operation. Only the text field's focus lives here.
struct ReviewComposer<Options: View>: View {
    let title: String
    let context: String
    let submitTitle: String
    @Binding var draft: String
    var submitting = false
    var unavailable: String? = nil
    var problem: String? = nil
    let cancel: () -> Void
    let submit: () -> Void
    @ViewBuilder let options: () -> Options
    @Environment(\.workspaceVisualTheme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(RemileType.heading).accessibilityAddTraits(.isHeader)
            if !context.isEmpty {
                Text(context).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            options()
            TextField("Write a message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(2...5)
                .font(RemileType.callout)
                .padding(8)
                .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .strokeBorder(focused ? RemileStyle.accent : RemileStyle.ink.opacity(0.23))
                        .allowsHitTesting(false)
                }
                .focused($focused)
                .onAppear { focused = true }
                .onExitCommand { if !submitting { cancel() } }
                .disabled(submitting)
                .accessibilityLabel(title)
            if let message = problem ?? unavailable {
                Text(message).font(RemileType.small).foregroundStyle(problem == nil ? RemileStyle.secondaryInk : RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    cancelButton
                    Spacer(minLength: 4)
                    if submitting { submissionProgress }
                    submitButton
                }.fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity)
                VStack(alignment: .trailing, spacing: RemileControl.spacing) {
                    if submitting { submissionProgress }
                    RemileActionRow { cancelButton; submitButton }
                }
            }
        }.padding(12)
    }

    private var cancelButton: some View {
        Button("Cancel", action: cancel).buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(submitting)
    }

    private var submitButton: some View {
        Button(submitTitle, action: submit)
            .buttonStyle(RemileActionStyle(emphasis: .primary))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(submitting || unavailable != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .remileHelp(submitTitle + " (⌘Return)")
    }

    private var submissionProgress: some View {
        RemileProgress().controlSize(.small).accessibilityLabel("Sending reply")
    }
}
