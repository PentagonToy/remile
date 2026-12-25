import SwiftUI

struct PreferencePage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18, content: content)
                .padding(.horizontal, 22)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .font(theme.controlFont)
        .buttonStyle(RemileActionStyle())
        .toggleStyle(RemileSwitchStyle())
        .labeledContentStyle(PreferenceValueStyle())
    }
}

private struct PreferenceValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: RemileControl.spacing) {
            configuration.label
            Spacer(minLength: RemileControl.spacing)
            configuration.content
        }
        .frame(minHeight: RemileControl.iconSlot)
    }
}

struct PreferenceSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        let retro = theme == .retro
        return VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(theme.controlFont.weight(retro ? .semibold : .bold))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, RemileControl.rowSpacing)
                    .frame(height: 36)
                    .background(theme.toolbar)
                WorkspaceRule(emphasized: true)
            }
            VStack(alignment: .leading, spacing: RemileControl.rowSpacing, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(RemileControl.rowSpacing)
                .background(theme.field)
        }
        .popFrame(!retro, radius: theme.cardRadius)
        .overlay {
            if retro {
                Rectangle().strokeBorder(RemileStyle.ink.opacity(contrast == .increased ? 0.55 : 0.28))
                    .allowsHitTesting(false)
            }
        }
    }
}

struct PreferenceProgress: View {
    let message: String
    @Environment(\.workspaceVisualTheme) private var theme

    init(_ message: String) { self.message = message }

    var body: some View {
        VStack(spacing: RemileControl.spacing) {
            RemileProgress()
                .accessibilityHidden(true)
            Text(message).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, RemileControl.spacing)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct PreferenceFieldStyle: ViewModifier {
    var focused: Bool? = nil
    @FocusState private var fieldFocused: Bool
    @Environment(\.workspaceVisualTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        Group {
            if focused == nil { content.focused($fieldFocused) }
            else { content }
        }.textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .frame(minHeight: RemileControl.height)
            .background(theme.field, in: shape)
            .overlay {
                let hasFocus = focused ?? fieldFocused
                shape.strokeBorder(hasFocus ? theme.accent : theme == .pop ? RemilePop.edge : theme.ink.opacity(0.38),
                                   lineWidth: hasFocus ? 2 : theme == .pop ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
    }
}

struct PreferenceChoiceStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
            .background(selected ? RemileStyle.accent.opacity(0.14) : RemileStyle.surface,
                        in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .overlay {
                if theme == .retro {
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .strokeBorder(selected ? theme.accent : theme.ink.opacity(0.18), lineWidth: selected ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
            }
            .popFrame(theme == .pop, radius: theme.controlRadius)
            .contentShape(Rectangle())
            .modifier(RemilePointerFeedback())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct PreferenceSelectionMark: View {
    let selected: Bool
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme == .retro ? 1 : 2)
        return shape.fill(selected ? theme.primaryFill : theme.field)
            .overlay {
                shape.strokeBorder(theme == .pop ? RemilePop.edge : selected ? theme.accent : theme.secondaryInk,
                                   lineWidth: theme == .pop ? 1.5 : 1)
            }
            .overlay {
                if selected {
                    SymbolIcon(systemName: "checkmark", slot: RemileSymbol.detailSize, pointSize: 10)
                        .foregroundStyle(theme.primaryInk)
                }
            }
            .frame(width: 14, height: 14)
            .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
            .accessibilityHidden(true)
    }
}


struct RemileCheckboxStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: RemileControl.spacing) {
                PreferenceSelectionMark(selected: configuration.isOn)
                if showsLabel { configuration.label }
            }.frame(minHeight: RemileControl.height).contentShape(Rectangle())
        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
            .opacity(enabled ? 1 : 0.45)
            .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}
