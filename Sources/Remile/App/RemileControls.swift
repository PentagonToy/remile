import SwiftUI

/// Window controls share one readable type size and hit area. Document type stays independent.
enum RemileControl {
    static let height: CGFloat = 28
    static let spacing: CGFloat = 8
    static let rowSpacing: CGFloat = 12
    static let toolHit: CGFloat = 32
    static let iconSlot: CGFloat = 20
    static let workspaceBarHeight: CGFloat = 40
    static let tabVerticalInset: CGFloat = 4

    // Reserve the same width when either the theme or the selected state changes.
    static func labelWidth(_ title: String) -> CGFloat {
        let title = title as NSString
        let retro = NSFont.monospacedSystemFont(ofSize: WorkspaceVisualTheme.retro.controlPointSize, weight: .semibold)
        let pop = NSFont.systemFont(ofSize: WorkspaceVisualTheme.pop.controlPointSize, weight: .semibold)
        return ceil(max(title.size(withAttributes: [.font: retro]).width, title.size(withAttributes: [.font: pop]).width))
    }
}

enum DocumentTabMetrics {
    static let height: CGFloat = 38
    static let labelHeight: CGFloat = 30
    static let minimumWidth: CGFloat = 92
    static let maximumWidth: CGFloat = 220
    static let spacing: CGFloat = 4
    static let inset: CGFloat = 10
    static let markerWidth: CGFloat = 3
    static let markerHeight: CGFloat = 24
}

struct RemileActionStyle: ButtonStyle {
    enum Emphasis: Equatable { case standard, primary, quiet }
    var emphasis: Emphasis = .standard
    var disabledOpacity = 0.4
    var compactIcon = false
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        let raised = theme == .pop && emphasis != .quiet
        return configuration.label.font(theme.controlFont.weight(theme == .pop && emphasis == .primary ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, compactIcon ? 0 : emphasis == .quiet ? 6 : 10)
            .frame(minWidth: RemileControl.height, minHeight: RemileControl.height)
            .foregroundStyle(configuration.role == .destructive ? RemileStyle.warning : emphasis == .primary ? theme.primaryInk : theme.ink)
            .background(emphasis == .primary ? theme.primaryFill : emphasis == .quiet ? .clear : theme.field, in: shape)
            .overlay {
                if theme == .retro && emphasis != .quiet {
                    shape
                        .strokeBorder(RemileStyle.ink.opacity(emphasis == .primary ? 0.62 : 0.38), lineWidth: 1)
                        .allowsHitTesting(false)
                    if enabled && configuration.isPressed {
                        shape
                            .strokeBorder(emphasis == .primary ? RemileStyle.onAccent.opacity(0.52) : theme.accent.opacity(0.66), lineWidth: 1)
                            .padding(2)
                            .allowsHitTesting(false)
                    }
                }
            }
            .popFrame(raised, radius: theme.controlRadius, depth: enabled ? (emphasis == .primary ? 3 : 2) : 0,
                      pressed: configuration.isPressed)
            .contentShape(shape)
            .modifier(RemilePointerFeedback())
            .opacity(enabled ? (configuration.isPressed && !raised ? 0.72 : 1) : disabledOpacity)
    }
}

struct RemileSwitchStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    @RemileMotionDisabled private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let retro = theme == .retro
        let on = configuration.isOn
        let track = RoundedRectangle(cornerRadius: theme.controlRadius)
        let thumb = RoundedRectangle(cornerRadius: retro ? 0 : 2)
        return Button { configuration.isOn.toggle() } label: {
            HStack(spacing: RemileControl.spacing) {
                if showsLabel {
                    configuration.label.foregroundStyle(RemileStyle.ink)
                    Spacer(minLength: RemileControl.spacing)
                }
                track.fill(trackColor(on: on, retro: retro))
                    .overlay { track.strokeBorder(retro ? (on ? theme.accent : theme.secondaryInk.opacity(0.7)) : RemilePop.edge,
                                                  lineWidth: retro ? 1 : 1.5) }
                    .overlay(alignment: on ? .trailing : .leading) {
                        thumb.fill(on ? (retro ? theme.accent : theme.primaryInk) : theme.secondaryInk)
                            .frame(width: 14, height: 14)
                            .padding(.horizontal, 3)
                    }
                    .frame(width: 38, height: 20)
                    .animation(reduceMotion ? nil : RemileMotion.feedback, value: on)
            }
            .frame(minHeight: RemileControl.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .opacity(enabled ? 1 : 0.45)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    }

    private func trackColor(on: Bool, retro: Bool) -> Color {
        if on { return retro ? theme.accent.opacity(0.16) : theme.primaryFill }
        return theme.field
    }
}

/// Fast operations do not flash an activity indicator.
struct DeferredProgress<Content: View>: View {
    @State private var visible = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if visible { content() }
        }.task {
            do {
                try await Task.sleep(for: .milliseconds(350))
                visible = true
            } catch {}
        }
    }
}

/// A short, mutually exclusive choice. Real buttons retain focus, keyboard and accessibility support.
struct RemileSegmentedControl<Selection: Hashable>: View {
    let title: String
    var inToolbar = false
    @Binding var selection: Selection
    let options: [Selection]
    let label: (Selection) -> String
    var hint: ((Selection) -> String)? = nil
    var symbol: ((Selection) -> String)? = nil
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        let highlightInset: CGFloat = inToolbar ? 0 : 2
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                let segment = Button { selection = option } label: {
                    Group {
                        if let symbol { SymbolIcon(systemName: symbol(option)) }
                        else { Text(label(option)).font(theme.controlFont.weight(selected ? .semibold : .regular)).lineLimit(1) }
                    }
                        .foregroundStyle(selected ? (theme == .pop ? theme.primaryInk : theme.ink) : theme.secondaryInk)
                        .frame(maxWidth: .infinity).frame(height: RemileControl.height)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: theme.controlRadius)
                                    .fill(theme == .pop ? theme.primaryFill : theme.accent.opacity(inToolbar ? 0.16 : 0.22))
                                    .overlay {
                                        if theme == .retro {
                                            RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(RemileStyle.accent.opacity(0.7))
                                        }
                                    }
                                    .popFrame(theme == .pop, radius: theme.controlRadius)
                                    .padding(highlightInset)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(RemilePressStyle())
                    .modifier(RemilePointerFeedback(horizontalInset: highlightInset, verticalInset: highlightInset))
                    .accessibilityLabel(label(option)).accessibilityAddTraits(selected ? .isSelected : [])
                if let hint { segment.remileHelp(hint(option)) }
                else { segment }
            }
        }.padding(inToolbar ? 3 : 0)
            .background(inToolbar ? Color.clear : theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .popFrame(theme == .pop && !inToolbar, radius: theme.controlRadius)
            .overlay {
                if theme == .retro && !inToolbar {
                    RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(RemileStyle.ink.opacity(0.22))
                        .allowsHitTesting(false)
                }
            }
            .opacity(enabled ? 1 : 0.4)
            .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

struct RemileMenuLabel<Label: View>: View {
    var iconOnly = false
    var showsIndicator = true
    var minimumHeight = RemileControl.height
    var minimumLabelWidth: CGFloat? = nil
    @ViewBuilder let label: () -> Label
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let padding: CGFloat = iconOnly ? 0 : 9
        let indicatorWidth = showsIndicator ? RemileSymbol.detailSize + RemileControl.spacing : 0
        let contentWidth = minimumLabelWidth.map { $0 + indicatorWidth + 2 * padding } ?? 0
        HStack(spacing: RemileControl.spacing) {
            label()
            if showsIndicator {
                SymbolIcon(systemName: "chevron.down", slot: RemileSymbol.detailSize, pointSize: 10)
                    .foregroundStyle(RemileStyle.secondaryInk).accessibilityHidden(true)
            }
        }
        .font(theme.controlFont)
        .foregroundStyle(RemileStyle.ink)
        .padding(.horizontal, padding)
        .frame(minWidth: max(iconOnly ? RemileControl.toolHit : RemileControl.height, contentWidth), minHeight: minimumHeight)
        .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay {
            if theme == .retro {
                RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(RemileStyle.ink.opacity(0.38))
                    .allowsHitTesting(false)
            }
        }
        .popFrame(theme == .pop, radius: theme.controlRadius, depth: enabled ? 2 : 0)
        .contentShape(Rectangle())
        .modifier(RemilePointerFeedback())
        .opacity(enabled ? 1 : 0.4)
    }
}

struct RemileMenuCommand {
    let title: String
    var checked = false
    var enabled = true
    var startsGroup = false
    var role: ButtonRole? = nil
    var shortcut: KeyboardShortcut? = nil
    var symbol: String? = nil
    var swatch: Color? = nil
    var children: [Self]? = nil
    var action: () -> Void = {}

    var isEnabled: Bool { enabled && children?.isEmpty != true }
}

/// An app-owned command menu shares the same actions in both interface styles.
struct RemileCommandMenu<Label: View>: View {
    let title: String
    var iconOnly = false
    var minimumHeight = RemileControl.height
    var minimumLabelWidth: CGFloat? = nil
    var showsIndicator = false
    var presentation: Binding<Bool>? = nil
    let commands: [RemileMenuCommand]
    @ViewBuilder let label: () -> Label
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var showsCommands = false
    @State private var submenu: Int?
    private var visibility: Binding<Bool> { presentation ?? $showsCommands }

    var body: some View {
        Button {
            submenu = nil
            visibility.wrappedValue.toggle()
        } label: { trigger }
            .buttonStyle(RemilePressStyle())
            .background {
                RemileDropdownPanel(isPresented: visibility) { menu }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .onChange(of: theme) { visibility.wrappedValue = false }
            .disabled(commands.isEmpty)
            .accessibilityLabel(title)
    }

    private var menu: some View {
        let parent = submenu.flatMap { commands.indices.contains($0) ? commands[$0] : nil }
        let items: [RemileMenuCommand] = if let parent, let children = parent.children {
            [.init(title: parent.title, symbol: "chevron.left") { submenu = nil }] + children
        } else {
            commands
        }
        let back: (() -> Void)? = parent == nil ? nil : { submenu = nil }
        return RemileMenuChoices(
            title: parent?.title ?? title, selection: items.firstIndex(where: { $0.checked && $0.isEnabled }),
            options: Array(items.indices), label: { items[$0].title }, hint: nil,
            choose: { index in
                let item = items[index]
                if item.children != nil { submenu = index }
                else if parent != nil && index == 0 { submenu = nil }
                else {
                    visibility.wrappedValue = false
                    item.action()
                }
            }, dismiss: { visibility.wrappedValue = false },
            separatorBefore: { items[$0].startsGroup || (parent != nil && $0 == 1) },
            isChecked: { items[$0].checked },
            isEnabled: { items[$0].isEnabled },
            isDestructive: { items[$0].role == .destructive },
            shortcut: { items[$0].shortcut },
            symbol: { items[$0].symbol }, swatch: { items[$0].swatch },
            hasSubmenu: { items[$0].children != nil }, back: back
        ).id(submenu)
    }

    @ViewBuilder private var trigger: some View {
        if iconOnly {
            HStack(spacing: 6) {
                label()
                if showsIndicator { SymbolIcon(systemName: "chevron.down", slot: RemileControl.iconSlot - 4, pointSize: RemileSymbol.detailSize) }
            }
            .frame(width: showsIndicator ? nil : RemileControl.toolHit, height: RemileControl.toolHit)
            .foregroundStyle(RemileStyle.ink).contentShape(Rectangle())
            .modifier(RemilePointerFeedback())
        } else {
            RemileMenuLabel(minimumHeight: minimumHeight, minimumLabelWidth: minimumLabelWidth, label: label)
        }
    }
}

/// Render the same actions when a surface also offers a native context menu.
struct RemileContextMenuItems: View {
    let commands: [RemileMenuCommand]

    var body: some View {
        ForEach(commands.indices, id: \.self) { index in
            let command = commands[index]
            if command.startsGroup && index > 0 { Divider() }
            if let children = command.children {
                Menu(command.title) { RemileContextMenuItems(commands: children) }
                    .disabled(!command.isEnabled)
            } else {
                Button(command.title, role: command.role, action: command.action)
                    .disabled(!command.isEnabled)
            }
        }
    }
}

struct RemileMenuPicker<Selection: Hashable>: View {
    let title: String
    let value: String
    @Binding var selection: Selection
    let options: [Selection]
    let label: (Selection) -> String
    var hint: ((Selection) -> String)? = nil
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var showsChoices = false

    var body: some View {
        Button { showsChoices.toggle() } label: { RemileMenuLabel { valueLabel } }
            .buttonStyle(RemilePressStyle()).disabled(options.isEmpty)
            .background {
                RemileDropdownPanel(isPresented: $showsChoices) {
                    RemileMenuChoices(title: title, selection: selection, options: options, label: label, hint: hint,
                                      choose: { selection = $0; showsChoices = false }, dismiss: { showsChoices = false })
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .onChange(of: theme) { showsChoices = false }
            .accessibilityLabel(title).accessibilityValue(value)
    }

    private var valueLabel: some View { Text(value).lineLimit(1).truncationMode(.middle) }
}

struct RemileMenuChoices<Selection: Hashable>: View {
    let title: String
    let selection: Selection?
    let options: [Selection]
    let label: (Selection) -> String
    let hint: ((Selection) -> String)?
    let choose: (Selection) -> Void
    let dismiss: () -> Void
    var rowFont: ((Selection) -> Font)? = nil
    var separatorBefore: ((Selection) -> Bool)? = nil
    var isChecked: ((Selection) -> Bool)? = nil
    var isEnabled: ((Selection) -> Bool)? = nil
    var isDestructive: ((Selection) -> Bool)? = nil
    var shortcut: ((Selection) -> KeyboardShortcut?)? = nil
    var symbol: ((Selection) -> String?)? = nil
    var swatch: ((Selection) -> Color?)? = nil
    var nativeImage: ((Selection) -> NSImage?)? = nil
    var hasSubmenu: ((Selection) -> Bool)? = nil
    var back: (() -> Void)? = nil
    var maximumVisibleRows = 10
    @State private var active: Int?
    @State private var search = ""
    @State private var lastKey = Date.distantPast
    @FocusState private var keyboardFocused: Bool
    @Environment(\.workspaceVisualTheme) private var theme
    private let rowInset = RemileControl.spacing + 3

    var body: some View {
        let showsIcons = options.contains { option in
            swatch?(option) != nil || symbol?(option) != nil || nativeImage?(option) != nil
        }
        let showsCheckmarks = !showsIcons || options.contains { isChecked?($0) ?? ($0 == selection) }
        let visibleRows = min(options.count, maximumVisibleRows)
        let overflows = options.count > visibleRows
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(options.indices, id: \.self) { index in
                        let option = options[index]
                        let selected = isChecked?(option) ?? (option == selection)
                        let enabled = canChoose(option)
                        let key = shortcut?(option)
                        Button(role: isDestructive?(option) == true ? .destructive : nil) { choose(option) } label: {
                            HStack(spacing: RemileControl.spacing) {
                                if showsCheckmarks {
                                    SymbolIcon(systemName: "checkmark", slot: RemileSymbol.detailSize, pointSize: 10)
                                        .foregroundStyle(RemileStyle.accent).opacity(selected ? 1 : 0).accessibilityHidden(true)
                                }
                                if showsIcons {
                                    rowIcon(option)
                                        .frame(width: RemileSymbol.detailSize, height: RemileSymbol.detailSize)
                                        .accessibilityHidden(true)
                                }
                                Text(label(option)).font(rowFont?(option) ?? theme.controlFont).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(isDestructive?(option) == true ? RemileStyle.warning : RemileStyle.ink)
                                    .layoutPriority(1)
                                Spacer(minLength: 0)
                                if let key {
                                    Text(Self.keyLabel(key)).font(theme.controlFont)
                                        .foregroundStyle(theme.secondaryInk).fixedSize()
                                }
                                if hasSubmenu?(option) == true {
                                    SymbolIcon(systemName: "chevron.right", slot: RemileSymbol.detailSize, pointSize: 10)
                                        .foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, rowInset).frame(height: RemileControl.height)
                            .background(active == index ? theme.accent.opacity(0.17) : .clear)
                            .overlay(alignment: .top) {
                                if separatorBefore?(option) == true { WorkspaceRule(subdued: true) }
                            }
                            .contentShape(Rectangle())
                        }.buttonStyle(RemilePressStyle())
                            .keyboardShortcut(key)
                            .disabled(!enabled).opacity(enabled ? 1 : 0.45)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .remileHelp(hint?(option) ?? label(option))
                            .onHover { if $0 && enabled { active = index } }
                            .id(index)
                    }
                }
            }.scrollIndicators(overflows ? .visible : .hidden)
            .onAppear {
                active = selection.flatMap { canChoose($0) ? options.firstIndex(of: $0) : nil }
                    ?? options.firstIndex(where: canChoose)
                if let active { scroll.scrollTo(active) }
                keyboardFocused = true
            }
            .onChange(of: active) { _, active in if let active { scroll.scrollTo(active) } }
        }
        .focusable().focused($keyboardFocused).focusEffectDisabled()
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in move(from: (active ?? options.count) - 1, step: -1) }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in move(from: (active ?? -1) + 1, step: 1) }
        .onKeyPress(.leftArrow) {
            guard let back else { return .ignored }
            back()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard let active, options.indices.contains(active), hasSubmenu?(options[active]) == true else { return .ignored }
            return accept()
        }
        .onKeyPress(.home) { move(from: 0, step: 1) }
        .onKeyPress(.end) { move(from: options.count - 1, step: -1) }
        .onKeyPress(.return, action: accept)
        .onKeyPress(.space, action: accept)
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onKeyPress(action: typeAhead)
        .font(theme.controlFont)
        .foregroundStyle(RemileStyle.ink)
        .frame(width: listWidth(extraIconColumn: showsIcons && showsCheckmarks, overflows: overflows),
               height: CGFloat(visibleRows) * RemileControl.height)
        .background(theme.field)
        .overlay {
            if theme == .retro {
                Rectangle().strokeBorder(theme.ink.opacity(0.42)).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    @ViewBuilder private func rowIcon(_ option: Selection) -> some View {
        if let color = swatch?(option) {
            Circle().fill(color).frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(theme.ink.opacity(0.35), lineWidth: 0.5))
        } else if let icon = symbol?(option) {
            SymbolIcon(systemName: icon, slot: RemileSymbol.detailSize, pointSize: RemileSymbol.detailSize)
                .foregroundStyle(theme.secondaryInk)
        } else if let image = nativeImage?(option) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Color.clear
        }
    }

    private func listWidth(extraIconColumn: Bool, overflows: Bool) -> CGFloat {
        let font = theme == .retro
            ? NSFont.monospacedSystemFont(ofSize: theme.controlPointSize, weight: .regular)
            : NSFont.systemFont(ofSize: theme.controlPointSize)
        let gap = RemileControl.spacing
        let iconWidth = extraIconColumn ? RemileSymbol.detailSize + gap : 0
        let fixedWidth = rowInset * 2 + RemileSymbol.detailSize + gap * 2 + iconWidth
        let scrollerWidth = overflows ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let widest = options.map { option -> CGFloat in
            let titleWidth = (label(option) as NSString).size(withAttributes: [.font: font]).width
            let keyWidth = shortcut?(option).map { (Self.keyLabel($0) as NSString).size(withAttributes: [.font: font]).width + gap } ?? 0
            let trailingIcon = hasSubmenu?(option) == true ? RemileSymbol.detailSize + gap : 0
            return titleWidth + keyWidth + trailingIcon
        }.max() ?? 0
        return min(480, max(152, ceil(widest + fixedWidth + scrollerWidth) + 2))
    }

    private static func keyLabel(_ shortcut: KeyboardShortcut) -> String {
        let marks: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let key = shortcut.key.character == KeyEquivalent.return.character ? "↩" : String(shortcut.key.character).uppercased()
        return marks.filter { shortcut.modifiers.contains($0.0) }.map(\.1).joined() + key
    }

    private func canChoose(_ option: Selection) -> Bool { isEnabled?(option) != false }

    private func move(from index: Int, step: Int) -> KeyPress.Result {
        let end = step > 0 ? options.count : -1
        if let next = stride(from: index, to: end, by: step).first(where: {
            options.indices.contains($0) && canChoose(options[$0])
        }) { active = next }
        search = ""
        return .handled
    }

    private func accept() -> KeyPress.Result {
        guard let active, options.indices.contains(active), canChoose(options[active]) else { return .handled }
        choose(options[active])
        return .handled
    }

    private func typeAhead(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .control, .option]).isEmpty,
              press.characters.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return .ignored }
        let now = Date()
        search = (now.timeIntervalSince(lastKey) < 0.7 ? search : "") + press.characters
        lastKey = now
        let match = options.firstIndex { canChoose($0) && label($0).range(of: search, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
        if let match { active = match }
        return .handled
    }
}

struct WorkspaceTabs<Selection: Hashable>: View {
    let title: String
    @Binding var selection: Selection
    let options: [Selection]
    var height = DocumentTabMetrics.height
    var horizontalPadding: CGFloat = 7
    var help: ((Selection) -> String?)? = nil
    let label: (Selection) -> String
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                if let help {
                    tab(option).remileHelp(help(option) ?? "")
                } else {
                    tab(option)
                }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func tab(_ option: Selection) -> some View {
        let selected = option == selection
        let name = label(option)
        let labelWidth = RemileControl.labelWidth(name)
        return Button { selection = option } label: {
            Text(name).font(theme.controlFont.weight(selected ? .semibold : .regular))
                .lineLimit(1).foregroundStyle(selected ? RemileStyle.ink : RemileStyle.secondaryInk)
                .frame(idealWidth: labelWidth, maxWidth: labelWidth)
                .padding(.horizontal, horizontalPadding).frame(height: height)
                .modifier(WorkspaceTabSelection(selected: selected, verticalInset: RemileControl.tabVerticalInset))
                .contentShape(Rectangle())
        }.buttonStyle(RemilePressStyle())
            .modifier(RemilePointerFeedback(horizontalInset: WorkspaceTabSelection.borderInset, verticalInset: RemileControl.tabVerticalInset))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct WorkspaceTabSelection: ViewModifier {
    static let borderInset: CGFloat = 1
    static let popUnderlineInset: CGFloat = 4
    let selected: Bool
    var verticalInset: CGFloat = 0
    @Environment(\.workspaceVisualTheme) private var theme

    func body(content: Content) -> some View {
        content
            .background {
                if selected && theme == .retro {
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .fill(theme.field)
                        .overlay {
                            RoundedRectangle(cornerRadius: theme.controlRadius)
                                .strokeBorder(RemileStyle.ink.opacity(0.36))
                        }
                        .padding(.horizontal, Self.borderInset).padding(.vertical, verticalInset)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if selected && theme == .pop {
                    Rectangle().fill(theme.primaryFill).frame(height: 2.5)
                        .padding(.horizontal, Self.popUnderlineInset).allowsHitTesting(false)
                }
            }
    }
}

struct RemileSettingsStepper<Value: Strideable & Comparable>: View where Value.Stride: SignedNumeric {
    let title: String
    @Binding var value: Value
    let range: ClosedRange<Value>
    let formatted: String
    var step: Value.Stride = 1
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing: RemileControl.spacing) {
                Text(formatted).monospacedDigit().fixedSize()
                Button {
                    value = max(range.lowerBound, value.advanced(by: -step))
                } label: {
                    SymbolIcon(systemName: "minus", pointSize: RemileSymbol.detailSize)
                }
                .disabled(value <= range.lowerBound).accessibilityLabel("Decrease " + title)
                Button {
                    value = min(range.upperBound, value.advanced(by: step))
                } label: {
                    SymbolIcon(systemName: "plus", pointSize: RemileSymbol.detailSize)
                }
                .disabled(value >= range.upperBound).accessibilityLabel("Increase " + title)
            }.fixedSize().buttonStyle(RemileActionStyle(compactIcon: true))
        }
        .accessibilityRepresentation {
            Stepper(title, value: $value, in: range, step: step).accessibilityValue(formatted)
        }
    }
}

/// App-owned toolbar controls draw one surface, without an extra system glass group.
struct RemileToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder let content: () -> Content
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: placement) { content().buttonStyle(.plain) }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { content().buttonStyle(.plain) }
        }
    }
}

struct RemileNavigationLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: RemileControl.spacing) {
            configuration.icon.frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
            configuration.title
        }
    }
}

/// Pointer feedback is transient and local to each rendered control.
struct RemilePointerFeedback: ViewModifier {
    var horizontalInset: CGFloat = 0
    var verticalInset: CGFloat = 0
    private final class Pointer: ObservableObject { @Published var hovering = false }
    @StateObject private var pointer = Pointer()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileMotionDisabled private var reduceMotion
    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .fill(RemileStyle.ink.opacity(enabled && pointer.hovering ? 0.045 : 0))
                .padding(.horizontal, horizontalInset).padding(.vertical, verticalInset)
                .allowsHitTesting(false)
        }.onHover { pointer.hovering = $0 }
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: pointer.hovering)
    }
}

/// Optical adjustments keep document actions balanced within fixed hit areas.
struct DocumentActionIcon: View {
    enum Action { case save, export }
    let action: Action
    var body: some View {
        SymbolIcon(systemName: action == .save ? "square.and.arrow.down" : "square.and.arrow.up",
                   pointSize: action == .save ? RemileSymbol.saveSize : RemileSymbol.exportSize,
                   opticalOffset: action == .save ? RemileSymbol.saveOffset : RemileSymbol.exportOffset)
            .foregroundStyle(RemileStyle.ink)
    }
}


enum RemileSymbol {
    static let size: CGFloat = 16
    static let detailSize: CGFloat = 13
    static let menuSize: CGFloat = 14
    static let emptySlot: CGFloat = 44
    static let emptySize: CGFloat = 32
    static let saveSize: CGFloat = 15
    static let exportSize: CGFloat = 17
    static let appleIntelligenceSize: CGFloat = 20
    static let saveOffset: CGFloat = -1.5
    static let exportOffset: CGFloat = -1
    static let drawingPencilOffset: CGFloat = -1
    static let highlighterOffset: CGFloat = -0.5
}

struct RemileEmptyState: View {
    let title: String
    let systemImage: String
    var detail: String?

    init(_ title: String, systemImage: String, detail: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
    }

    var body: some View {
        VStack(spacing: RemileControl.spacing) {
            SymbolIcon(systemName: systemImage, slot: RemileSymbol.emptySlot, pointSize: RemileSymbol.emptySize)
                .foregroundStyle(RemileStyle.secondaryInk).accessibilityHidden(true)
            Text(title).font(RemileType.heading).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk) }
        }
        .multilineTextAlignment(.center)
        .padding(16)
    }
}

struct ActionArtwork: View {
    enum Kind: String {
        case saveReference = "book-plus"
        case writingTools = "pencil-sparkles"
        case shelter = "shelter-rocket"
        case vaultStone = "vault-stone"
        case equation = "equation-sigma"
    }

    private let kind: Kind
    private let slot: CGFloat
    init(_ kind: Kind, slot: CGFloat = RemileControl.iconSlot) { self.kind = kind; self.slot = slot }

    private static let book = load(.saveReference)
    private static let pencil = load(.writingTools)
    private static let rocket = load(.shelter)
    private static let stone = load(.vaultStone)
    private static let equation = load(.equation)

    private static func load(_ kind: Kind) -> NSImage? {
        let name = kind.rawValue + ".svg"
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let urls = [Bundle.main.resourceURL?.appendingPathComponent("Brand/" + name),
                    root.appendingPathComponent("others/symbols/actions/" + name)]
        return urls.compactMap { $0 }.compactMap { NSImage(contentsOf: $0) }.first
    }

    var body: some View {
        let image = switch kind {
        case .saveReference: Self.book
        case .writingTools: Self.pencil
        case .shelter: Self.rocket
        case .vaultStone: Self.stone
        case .equation: Self.equation
        }
        Group {
            if let image {
                Image(nsImage: image).renderingMode(.template)
            } else {
                switch kind {
                case .saveReference: SymbolIcon(systemName: "text.book.closed")
                case .writingTools: SymbolIcon(systemName: "wand.and.stars")
                case .shelter: SymbolIcon(systemName: "airplane")
                case .vaultStone: SymbolIcon(systemName: "folder")
                case .equation: SymbolIcon(systemName: "sum")
                }
            }
        }
        .frame(width: slot, height: slot)
        .accessibilityHidden(true)
    }
}

/// All app-owned SF Symbols share a centred slot and rendering configuration.
struct SymbolIcon: View {
    let systemName: String
    var slot: CGFloat = RemileControl.iconSlot
    var pointSize: CGFloat = RemileSymbol.size
    var opticalOffset: CGFloat = 0

    var body: some View {
        let adjustment: CGSize = switch systemName {
        case "chevron.left": CGSize(width: 1, height: 0)
        case "chevron.right": CGSize(width: -0.5, height: 0)
        case "rotate.left": CGSize(width: -1.5, height: -1)
        case "rotate.right": CGSize(width: 1.5, height: -1)
        case "doc.badge.arrow.up", "doc.badge.plus", "externaldrive.badge.minus": CGSize(width: 1.5, height: 0)
        case "folder.badge.plus": CGSize(width: -1.5, height: 0)
        case "cloud", "cloud.fill": CGSize(width: 0, height: -0.5)
        default: .zero
        }
        Image(systemName: systemName)
            .font(.system(size: pointSize, weight: .regular))
            .imageScale(.medium).symbolRenderingMode(.monochrome)
            .offset(x: adjustment.width, y: opticalOffset + adjustment.height)
            .frame(width: slot, height: slot, alignment: .center)
    }
    static func nativeImage(systemName: String, description: String?, pointSize: CGFloat = RemileSymbol.size) -> NSImage? {
        NSImage(systemSymbolName: systemName, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular, scale: .medium))
    }
}

/// Labels retain native title-only and icon-only styles while sharing the symbol renderer.
struct SymbolLabel: View {
    let title: String
    let systemImage: String
    init(_ title: String, systemImage: String) { self.title = title; self.systemImage = systemImage }
    var body: some View { Label { Text(title) } icon: { SymbolIcon(systemName: systemImage) } }
}

struct SymbolLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: RemileControl.spacing) { configuration.icon; configuration.title }
    }
}

struct ExternalLink: View {
    let title: String
    let destination: URL
    @ObservedObject private var network = NetworkAccessState.shared

    init(_ title: String, destination: URL) {
        self.title = title
        self.destination = destination
    }

    var body: some View {
        Link(destination: destination) { ExternalLinkLabel(title) }
            .accessibilityHint("Opens in your browser")
            .disabled(network.offline)
    }
}

struct ExternalLinkLabel: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: RemileControl.spacing / 2) {
            Text(title)
            SymbolIcon(systemName: "arrow.up.forward", pointSize: RemileSymbol.detailSize).accessibilityHidden(true)
        }
    }
}

struct WorkspaceBackButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { SymbolIcon(systemName: "chevron.left").frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle()) }
            .buttonStyle(RemileToolStyle()).accessibilityLabel(title).remileHelp(title)
    }
}
