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
    static let compactPopoverWidth: CGFloat = 320
    static let guidancePopoverWidth: CGFloat = 480

    // Reserve the widest face, including selected rows, so switching style never moves a tab.
    private static let labelFonts = WorkspaceVisualTheme.allCases.map { theme in
        let face = theme.typeface
        let font = NSFont.systemFont(ofSize: face.size, weight: .semibold)
        guard let descriptor = font.fontDescriptor.withDesign(face.appKit) else { return font }
        return NSFont(descriptor: descriptor, size: face.size) ?? font
    }

    static func labelWidth(_ title: String) -> CGFloat {
        let title = title as NSString
        return ceil(labelFonts.reduce(CGFloat.zero) { max($0, title.size(withAttributes: [.font: $1]).width) })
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
                if theme != .pop && emphasis != .quiet {
                    shape
                        .strokeBorder(theme.ink.opacity(emphasis == .primary ? 0.62 : 0.38), lineWidth: 1)
                        .allowsHitTesting(false)
                    if enabled && configuration.isPressed {
                        shape
                            .strokeBorder(emphasis == .primary ? theme.onAccent.opacity(0.52) : theme.accent.opacity(0.66), lineWidth: 1)
                            .padding(2)
                            .allowsHitTesting(false)
                    }
                }
            }
            .popFrame(raised, radius: theme.controlRadius, depth: enabled ? (emphasis == .primary ? 2 : 1) : 0,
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
        let retro = theme != .pop
        let on = configuration.isOn
        let track = RoundedRectangle(cornerRadius: theme.controlRadius)
        let thumb = RoundedRectangle(cornerRadius: retro ? 0 : 2)
        return Button { configuration.isOn.toggle() } label: {
            HStack(spacing: RemileControl.spacing) {
                if showsLabel {
                    configuration.label.foregroundStyle(theme.ink)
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
                                        if theme != .pop {
                                            RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.accent.opacity(0.7))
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
                if theme != .pop && !inToolbar {
                    RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.ink.opacity(0.22))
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
    var busy = false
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
                Group {
                    if busy {
                        RemileProgress(tint: theme.ink).controlSize(.mini)
                    } else {
                        SymbolIcon(systemName: "chevron.down", slot: RemileSymbol.detailSize, pointSize: 10)
                            .foregroundStyle(theme.secondaryInk)
                    }
                }
                .frame(width: RemileSymbol.detailSize, height: RemileSymbol.detailSize)
                .accessibilityHidden(true)
            }
        }
        .font(theme.controlFont)
        .foregroundStyle(busy ? theme.secondaryInk : theme.ink)
        .padding(.horizontal, padding)
        .frame(minWidth: max(iconOnly ? RemileControl.toolHit : RemileControl.height, contentWidth), minHeight: minimumHeight)
        .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay {
            if theme != .pop {
                RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.ink.opacity(0.38))
                    .allowsHitTesting(false)
            }
        }
        .popFrame(theme == .pop, radius: theme.controlRadius, depth: enabled ? 1 : 0)
        .contentShape(Rectangle())
        .modifier(RemilePointerFeedback())
        .opacity(enabled || busy ? 1 : 0.4)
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
    var busy = false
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
            .disabled(commands.isEmpty || busy)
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
            .foregroundStyle(theme.ink).contentShape(Rectangle())
            .modifier(RemilePointerFeedback())
        } else {
            RemileMenuLabel(busy: busy, minimumHeight: minimumHeight, minimumLabelWidth: minimumLabelWidth, label: label)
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
                                        .foregroundStyle(theme.accent).opacity(selected ? 1 : 0).accessibilityHidden(true)
                                }
                                if showsIcons {
                                    rowIcon(option)
                                        .frame(width: RemileSymbol.detailSize, height: RemileSymbol.detailSize)
                                        .accessibilityHidden(true)
                                }
                                Text(label(option)).font(rowFont?(option) ?? theme.controlFont).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(isDestructive?(option) == true ? RemileStyle.warning : theme.ink)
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
        .foregroundStyle(theme.ink)
        .frame(width: listWidth(extraIconColumn: showsIcons && showsCheckmarks, overflows: overflows),
               height: CGFloat(visibleRows) * RemileControl.height)
        .background(theme.field)
        .overlay {
            if theme != .pop {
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
        let gap = RemileControl.spacing
        let iconWidth = extraIconColumn ? RemileSymbol.detailSize + gap : 0
        let fixedWidth = rowInset * 2 + RemileSymbol.detailSize + gap * 2 + iconWidth
        let scrollerWidth = overflows ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let widest = options.map { option -> CGFloat in
            let titleWidth = RemileControl.labelWidth(label(option))
            let keyWidth = shortcut?(option).map { RemileControl.labelWidth(Self.keyLabel($0)) + gap } ?? 0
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
                .lineLimit(1).foregroundStyle(selected ? theme.ink : theme.secondaryInk)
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
                if selected && theme != .pop {
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .fill(theme == .print ? theme.accent.opacity(0.12) : theme.field)
                        .overlay {
                            RoundedRectangle(cornerRadius: theme.controlRadius)
                                .strokeBorder(theme.ink.opacity(0.36))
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
                .fill(theme.ink.opacity(enabled && pointer.hovering ? 0.045 : 0))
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
                   pointSize: RemileSymbol.documentActionSize,
                   opticalOffset: RemileSymbol.documentActionOffset)
            .foregroundStyle(RemileStyle.ink)
    }
}


enum RemileSymbol {
    static let homeScale: CGFloat = 1.1
    static let navigationScale: CGFloat = 1.1
    static let navigationSurfSize: CGFloat = 18
    static let customAssetScale: CGFloat = 1.25
    static let size: CGFloat = 16
    static let detailSize: CGFloat = 13
    static let menuSize: CGFloat = 14
    static let documentActionSize: CGFloat = 16
    static let appleIntelligenceSize: CGFloat = 20
    static let documentActionOffset: CGFloat = -1
}

struct RemileEmptyState: View {
    let title: String
    var detail: String?
    @Environment(\.workspaceVisualTheme) private var theme

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(spacing: RemileControl.spacing) {
            Text(title).font(theme.panelHeadingFont).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(theme.controlFont).foregroundStyle(theme.secondaryInk) }
        }
        .multilineTextAlignment(.center)
        .padding(16)
    }
}

struct ActionArtwork: View {
    enum Kind: String {
        case saveReference = "book-plus"
        case shelter
        case vaultStone = "vault-stone"
        case equation = "equation-sigma"
    }

    private let kind: Kind
    private let slot: CGFloat
    init(_ kind: Kind, slot: CGFloat = RemileControl.iconSlot) { self.kind = kind; self.slot = slot }

    var body: some View {
        Group {
            switch kind {
            case .saveReference: SymbolIcon(systemName: "text.book.closed", slot: slot, artwork: .bookPlus)
            case .shelter: SymbolIcon(systemName: "airplane", slot: slot, artwork: .shelter)
            case .vaultStone: SymbolIcon(systemName: "folder", slot: slot, artwork: .vaultStone)
            case .equation: SymbolIcon(systemName: "sum", slot: slot, artwork: .equation)
            }
        }
        .frame(width: slot, height: slot)
        .accessibilityHidden(true)
    }
}

/// Original artwork and native fallbacks share a centred slot and rendering configuration.
struct SymbolIcon: View {
    enum Artwork { case shelter, pdf, markdown, latex, latexProject, word, copilot, pdfConvert, pdfCompress, filesCombine, zotero, bookPlus, vaultStone, equation, conference, remarkableScribble }
    private struct CustomSymbol {
        let image: NSImage
        let isSymbolAsset: Bool
    }
    let systemName: String
    var slot: CGFloat = RemileControl.iconSlot
    var pointSize: CGFloat = RemileSymbol.size
    var opticalOffset: CGFloat = 0
    var artwork: Artwork? = nil

    private static let leftPanel = customImage("sidebar-left")
    private static let rightPanel = customImage("sidebar-right")
    private static let undo = customImage("undo")
    private static let redo = customImage("redo")
    private static let search = customImage("search")
    private static let close = customImage("close")
    private static let add = customImage("add")
    private static let remove = customImage("remove")
    private static let folder = customImage("folder")
    private static let document = customImage("document")
    private static let trash = customImage("trash")
    private static let link = customImage("link")
    private static let more = customImage("more")
    private static let refresh = customImage("refresh")
    private static let home = customImage("home")
    private static let surf = customImage("surf")
    private static let reference = customImage("reference")
    private static let comment = customImage("comment")
    private static let edit = customImage("edit")
    private static let copy = customImage("copy")
    private static let external = customImage("external")
    private static let bookPlus = customImage("book-plus", source: "others/symbols/actions/book-plus.svg")
    private static let vaultStone = customImage("vault-stone", source: "others/symbols/actions/vault-stone.svg")
    private static let equation = customImage("equation-sigma", source: "others/symbols/actions/equation-sigma.svg")
    private static let conference = customImage("reference-conference", source: "others/symbols/reference/reference-conference.svg")
    private static let sourceBackground = customImage("source-background")
    private static let themeLight = customImage("theme-light")
    private static let themeDark = customImage("theme-dark")
    private static let overleaf = customImage("overleaf")
    private static let extensions = customImage("extensions")
    private static let shelter = customImage("shelter")
    private static let pdf = customImage("file-pdf")
    private static let markdown = customImage("file-markdown")
    private static let latex = customImage("file-latex")
    private static let latexProject = customImage("project-latex")
    private static let word = customImage("file-word")
    private static let pdfConvert = customImage("pdf-convert")
    private static let pdfCompress = customImage("pdf-compress")
    private static let filesCombine = customImage("files-combine")
    private static let copilot = customImage("copilot")
    private static let zotero = customImage("zotero")
    private static let remarkableScribble = customImage("remarkable-scribble")
    private static let settings = customImage("settings")
    private static let filter = customImage("filter")
    private static let filterActive = customImage("filter-active")
    private static let previous = customImage("previous")
    private static let next = customImage("next")
    private static let back = customImage("back")
    private static let forward = customImage("forward")
    private static let chevronUp = customImage("chevron-up")
    private static let chevronDown = customImage("chevron-down")
    private static let check = customImage("check")
    private static let save = customImage("save")
    private static let export = customImage("export")
    private static let stop = customImage("stop")
    private static let alignLeft = customImage("align-left")
    private static let alignCentre = customImage("align-centre")
    private static let alignRight = customImage("align-right")
    private static let alignJustify = customImage("align-justify")
    private static let rectangle = customImage("rectangle")
    private static let twoColumns = customImage("two-columns")
    private static let image = customImage("image")
    private static let table = customImage("table")
    private static let shapes = customImage("shapes")
    private static let statusSuccess = customImage("status-success")
    private static let statusError = customImage("status-error")
    private static let statusWarning = customImage("status-warning")
    private static let statusInfo = customImage("status-info")
    private static let fileAdd = customImage("file-add")
    private static let fileSearch = customImage("file-search")
    private static let folderAdd = customImage("folder-add")
    private static let attachment = customImage("attachment")
    private static let book = customImage("book")
    private static let checkbox = customImage("checkbox")
    private static let checkboxSelected = customImage("checkbox-selected")
    private static let checkboxMixed = customImage("checkbox-mixed")
    private static let tag = customImage("tag")
    private static let viewGrid = customImage("view-grid")
    private static let viewList = customImage("view-list")
    private static let cloudSync = customImage("cloud-sync")
    private static let cloudSynced = customImage("cloud-synced")
    private static let cloudAttention = customImage("cloud-attention")
    private static let cloudOffline = customImage("cloud-offline")
    private static let webpage = customImage("webpage")
    private static let thesis = customImage("thesis")
    private static let newspaper = customImage("newspaper")
    private static let collection = customImage("collection")
    private static let codeBraces = customImage("code-braces")
    private static let replace = customImage("replace")
    private static let sort = customImage("sort")
    private static let pencil = customImage("pencil")
    private static let library = customImage("library")
    private static let handwrittenNote = customImage("handwritten-note")
    private static let assist = customImage("assist")
    private static let evidence = customImage("evidence")
    private static let highlighter = customImage("highlighter")
    private static let rotateLeft = customImage("rotate-left")
    private static let rotateRight = customImage("rotate-right")
    private static let lockClosed = customImage("lock-closed")
    private static let lockOpen = customImage("lock-open")
    private static let duplicate = customImage("duplicate")
    private static let outline = customImage("outline")
    private static let adjustments = customImage("adjustments")
    private static let helpCircle = customImage("help-circle")
    private static let clearCircle = customImage("clear-circle")
    private static let passageQuote = customImage("passage-quote")
    private static let quoteComment = customImage("quote-comment")
    private static let pencilTip = customImage("pencil-tip")
    private static let expand = customImage("expand")
    private static let minusCircle = customImage("minus-circle")
    private static let errorOctagon = customImage("error-octagon")
    private static let target = customImage("target")
    private static let key = customImage("key")
    private static let circleOutline = customImage("circle-outline")
    private static let circleSolid = customImage("circle-solid")
    private static let circleSelected = customImage("circle-selected")
    private static let bold = customImage("bold")
    private static let italic = customImage("italic")
    private static let arrowUp = customImage("arrow-up")
    private static let formatText = customImage("format-text")
    private static let scanText = customImage("scan-text")
    private static let proofread = customImage("proofread")
    private static let portableTablet = customImage("portable-tablet")
    private static let portableComputer = customImage("portable-computer")
    private static let cloudDownload = customImage("cloud-download")
    private static let cloudSolid = customImage("cloud-solid")
    private static let driveMinus = customImage("drive-minus")
    private static let playSolid = customImage("play-solid")
    private static let terminal = customImage("terminal")
    private static let textCursor = customImage("text-cursor")
    private static let commentActive = customImage("comment-active")

    private static func customImage(_ name: String, source: String? = nil) -> CustomSymbol? {
        if let image = Bundle.main.image(forResource: NSImage.Name(name)) {
            return CustomSymbol(image: image, isSymbolAsset: true)
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let urls = [Bundle.main.resourceURL?.appendingPathComponent("RemileIcons/\(name).svg"),
                    Bundle.main.resourceURL?.appendingPathComponent("Brand/\(name).svg"),
                    root.appendingPathComponent(source ?? "design/icons/\(name).svg")]
        guard let image = urls.compactMap({ $0 }).compactMap({ NSImage(contentsOf: $0) }).first else { return nil }
        return CustomSymbol(image: image, isSymbolAsset: false)
    }

    private static func image(for artwork: Artwork) -> CustomSymbol? {
        switch artwork {
        case .shelter: Self.shelter
        case .pdf: Self.pdf
        case .markdown: Self.markdown
        case .latex: Self.latex
        case .latexProject: Self.latexProject
        case .word: Self.word
        case .pdfConvert: Self.pdfConvert
        case .pdfCompress: Self.pdfCompress
        case .filesCombine: Self.filesCombine
        case .copilot: Self.copilot
        case .zotero: Self.zotero
        case .remarkableScribble: Self.remarkableScribble
        case .bookPlus: Self.bookPlus
        case .vaultStone: Self.vaultStone
        case .equation: Self.equation
        case .conference: Self.conference
        }
    }

    private static func image(forSystemName systemName: String) -> CustomSymbol? {
        switch systemName {
        case "sidebar.left": Self.leftPanel
        case "sidebar.right": Self.rightPanel
        case "arrow.uturn.backward": Self.undo
        case "arrow.uturn.forward": Self.redo
        case "magnifyingglass": Self.search
        case "xmark": Self.close
        case "plus": Self.add
        case "minus": Self.remove
        case "folder": Self.folder
        case "doc.text": Self.document
        case "trash": Self.trash
        case "link": Self.link
        case "ellipsis": Self.more
        case "arrow.clockwise": Self.refresh
        case "house": Self.home
        case "water.waves": Self.surf
        case "books.vertical": Self.reference
        case "bubble.left.and.bubble.right": Self.comment
        case "square.and.pencil": Self.edit
        case "doc.on.doc": Self.copy
        case "arrow.up.forward": Self.external
        case "circle.lefthalf.filled": Self.sourceBackground
        case "sun.max": Self.themeLight
        case "moon": Self.themeDark
        case "leaf": Self.overleaf
        case "puzzlepiece.extension": Self.extensions
        case "gearshape": Self.settings
        case "line.3.horizontal.decrease": Self.filter
        case "line.3.horizontal.decrease.circle": Self.filterActive
        case "chevron.left": Self.previous
        case "chevron.right": Self.next
        case "arrow.left": Self.back
        case "arrow.right": Self.forward
        case "chevron.up": Self.chevronUp
        case "chevron.down": Self.chevronDown
        case "checkmark": Self.check
        case "square.and.arrow.down": Self.save
        case "square.and.arrow.up": Self.export
        case "stop.fill": Self.stop
        case "text.alignleft": Self.alignLeft
        case "text.aligncenter": Self.alignCentre
        case "text.alignright": Self.alignRight
        case "text.justify": Self.alignJustify
        case "rectangle": Self.rectangle
        case "rectangle.split.2x1": Self.twoColumns
        case "photo": Self.image
        case "tablecells": Self.table
        case "square.on.circle": Self.shapes
        case "checkmark.circle": Self.statusSuccess
        case "exclamationmark.circle": Self.statusError
        case "exclamationmark.triangle": Self.statusWarning
        case "info.circle": Self.statusInfo
        case "doc.badge.plus": Self.fileAdd
        case "doc.text.magnifyingglass": Self.fileSearch
        case "folder.badge.plus": Self.folderAdd
        case "paperclip": Self.attachment
        case "book.closed": Self.book
        case "doc.richtext": Self.pdf
        case "doc.on.clipboard": Self.copy
        case "square": Self.checkbox
        case "checkmark.square": Self.checkboxSelected
        case "minus.square": Self.checkboxMixed
        case "tag": Self.tag
        case "square.grid.2x2": Self.viewGrid
        case "list.bullet": Self.viewList
        case "icloud": Self.cloudSync
        case "checkmark.icloud": Self.cloudSynced
        case "exclamationmark.icloud": Self.cloudAttention
        case "icloud.slash": Self.cloudOffline
        case "globe": Self.webpage
        case "graduationcap": Self.thesis
        case "newspaper": Self.newspaper
        case "square.stack.3d.up": Self.collection
        case "curlybraces": Self.codeBraces
        case "arrow.left.arrow.right": Self.replace
        case "arrow.up.arrow.down": Self.sort
        case "pencil.line": Self.pencil
        case "doc": Self.document
        case "doc.plaintext": Self.document
        case "text.book.closed": Self.book
        case "text.bubble": Self.comment
        case "square.stack": Self.collection
        case "cloud": Self.cloudSync
        case "tray.full": Self.library
        case "scribble.variable": Self.handwrittenNote
        case "sparkles": Self.assist
        case "sparkle.magnifyingglass": Self.evidence
        case "highlighter": Self.highlighter
        case "rotate.left": Self.rotateLeft
        case "rotate.right": Self.rotateRight
        case "lock.fill": Self.lockClosed
        case "lock.open.fill": Self.lockOpen
        case "plus.square.on.square": Self.duplicate
        case "list.bullet.indent": Self.outline
        case "slider.horizontal.3": Self.adjustments
        case "questionmark.circle": Self.helpCircle
        case "xmark.circle.fill": Self.clearCircle
        case "text.quote": Self.passageQuote
        case "quote.bubble": Self.quoteComment
        case "pencil.tip": Self.pencilTip
        case "arrow.up.left.and.arrow.down.right": Self.expand
        case "minus.circle": Self.minusCircle
        case "xmark.octagon": Self.errorOctagon
        case "scope": Self.target
        case "key": Self.key
        case "circle": Self.circleOutline
        case "circle.fill": Self.circleSolid
        case "largecircle.fill.circle": Self.circleSelected
        case "bold": Self.bold
        case "italic": Self.italic
        case "arrow.up": Self.arrowUp
        case "textformat": Self.formatText
        case "text.viewfinder": Self.scanText
        case "text.badge.checkmark": Self.proofread
        case "ipad": Self.portableTablet
        case "laptopcomputer": Self.portableComputer
        case "icloud.and.arrow.down": Self.cloudDownload
        case "cloud.fill": Self.cloudSolid
        case "externaldrive.badge.minus": Self.driveMinus
        case "play.fill": Self.playSolid
        case "terminal": Self.terminal
        case "key.fill": Self.key
        case "text.cursor": Self.textCursor
        case "text.bubble.fill": Self.commentActive
        default: nil
        }
    }

    var body: some View {
        let custom = artwork.flatMap { Self.image(for: $0) } ?? Self.image(forSystemName: systemName)
        let adjustment: CGSize = switch systemName {
        case "chevron.left": CGSize(width: 1, height: 0)
        case "chevron.right": CGSize(width: -0.5, height: 0)
        case "doc.badge.arrow.up", "externaldrive.badge.minus": CGSize(width: 1.5, height: 0)
        case "cloud", "cloud.fill": CGSize(width: 0, height: -0.5)
        default: .zero
        }
        Group {
            if let custom, custom.isSymbolAsset {
                Image(nsImage: custom.image.withSymbolConfiguration(.init(pointSize: pointSize * RemileSymbol.customAssetScale, weight: .regular, scale: .medium)) ?? custom.image)
                    .renderingMode(.template).imageScale(.medium)
                    .offset(y: opticalOffset)
            } else if let custom {
                Image(nsImage: custom.image).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: min(slot, pointSize * 1.15), height: min(slot, pointSize * 1.15))
                    .offset(y: opticalOffset)
            } else {
                Image(systemName: systemName)
                    .font(.system(size: pointSize, weight: .regular))
                    .imageScale(.medium).symbolRenderingMode(.monochrome)
                    .offset(x: adjustment.width, y: opticalOffset + adjustment.height)
            }
        }.frame(width: slot, height: slot, alignment: .center)
    }
    static func nativeImage(artwork: Artwork, pointSize: CGFloat = RemileSymbol.size) -> NSImage? {
        nativeTemplate(image(for: artwork), pointSize: pointSize)
    }
    private static func nativeTemplate(_ source: CustomSymbol?, pointSize: CGFloat) -> NSImage? {
        guard let source, let image = source.image.copy() as? NSImage else { return nil }
        if source.isSymbolAsset {
            return image.withSymbolConfiguration(.init(pointSize: pointSize * RemileSymbol.customAssetScale, weight: .regular, scale: .medium))
        }
        image.size = NSSize(width: pointSize * 1.15, height: pointSize * 1.15)
        image.isTemplate = true
        return image
    }
    static func nativeImage(systemName: String, description: String?, pointSize: CGFloat = RemileSymbol.size,
                            useCustom: Bool = true) -> NSImage? {
        if useCustom, let image = nativeTemplate(image(forSystemName: systemName), pointSize: pointSize) { return image }
        return NSImage(systemSymbolName: systemName, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular, scale: .medium))
    }
}

/// Labels retain native title-only and icon-only styles while sharing the symbol renderer.
struct SymbolLabel: View {
    let title: String
    let systemImage: String
    let artwork: SymbolIcon.Artwork?
    init(_ title: String, systemImage: String, artwork: SymbolIcon.Artwork? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.artwork = artwork
    }
    var body: some View { Label { Text(title) } icon: { SymbolIcon(systemName: systemImage, artwork: artwork) } }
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
