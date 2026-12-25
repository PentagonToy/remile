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
            HStack {
                Button("Cancel", action: cancel).buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(submitting)
                Spacer(minLength: 4)
                if submitting { RemileProgress().controlSize(.small).accessibilityLabel("Sending reply") }
                Button(submitTitle, action: submit)
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(submitting || unavailable != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .remileHelp(submitTitle + " (⌘Return)")
            }
        }.padding(12)
    }
}
