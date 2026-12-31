import SwiftUI

enum RemileDialogSize: CGFloat {
    case confirmation = 400
    case decision = 440
    case form = 480
    case management = 600
    case browser = 720
    case splitBrowser = 820
    case workbench = 940
    case review = 1040
    case publisher = 1360

    static let margin: CGFloat = 16
    private var inset: CGFloat { self == .review ? 24 : Self.margin }

    func width(in available: CGFloat) -> CGFloat {
        min(rawValue, max(1, available - 2 * inset))
    }

    func height(_ preferred: CGFloat, in available: CGFloat) -> CGFloat {
        min(preferred, max(1, available - 2 * inset))
    }
}

extension EnvironmentValues {
    @Entry var remileDialogViewport: CGSize? = nil
}

private struct RemileDialogSizing: ViewModifier {
    let size: RemileDialogSize
    let height: CGFloat?
    @Environment(\.remileDialogViewport) private var viewport

    func body(content: Content) -> some View {
        content.frame(width: viewport.map { size.width(in: $0.width) } ?? size.rawValue,
                      height: height.map { preferred in viewport.map { size.height(preferred, in: $0.height) } ?? preferred })
    }
}

extension View {
    func remileDialogSize(_ size: RemileDialogSize, height: CGFloat? = nil) -> some View {
        modifier(RemileDialogSizing(size: size, height: height))
    }
}

private struct RemileModal<Dialog: View>: ViewModifier {
    let presented: Bool
    @ViewBuilder let dialog: (CGSize) -> Dialog
    @Environment(\.workspaceVisualTheme) private var theme

    func body(content: Content) -> some View {
        content.disabled(presented).accessibilityHidden(presented).allowsHitTesting(!presented)
            .transformEnvironment(\.workspaceCoveredByModal) { $0 = $0 || presented }
            .overlay {
                if presented {
                    GeometryReader { geometry in
                        ZStack {
                            Color.black.opacity(theme != .pop ? 0.53 : 0.37)
                                .ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
                                .accessibilityHidden(true)
                            dialog(geometry.size)
                                .environment(\.remileDialogViewport, geometry.size)
                                .modifier(RemileDialogSurface())
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
    }
}

struct RemileDialogSurface: ViewModifier {
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius)
        content.background(theme.canvas)
            .clipShape(shape)
            .overlay {
                if theme != .pop {
                    shape.strokeBorder(theme.ink.opacity(contrast == .increased ? 0.7 : 0.48)).allowsHitTesting(false)
                }
            }
            .shadow(color: theme != .pop ? .black.opacity(0.26) : .clear, radius: 5, y: 5)
            .popFrame(theme == .pop, radius: theme.cardRadius, depth: 5)
            .accessibilityElement(children: .contain)
    }
}

struct RemileDialogTitle: View {
    let title: String
    @Environment(\.workspaceVisualTheme) private var theme

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(theme.dialogHeadingFont)
            .frame(minHeight: 22, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct RemilePrompt<Content: View>: View {
    let title: String
    let actionTitle: String
    var availableWidth: CGFloat? = nil
    var size: RemileDialogSize = .confirmation
    var destructive = false
    var canConfirm = true
    var cancelTitle = "Cancel"
    let cancel: () -> Void
    let confirm: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.remileDialogViewport) private var viewport
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            RemileDialogTitle(title)
            content().onSubmit {
                if canConfirm && !destructive { confirm() }
            }
            RemileActionRow { actions }
        }
        .padding(RemileDialogSize.margin).frame(width: size.width(
            in: min(availableWidth ?? .infinity, viewport?.width ?? .infinity)
        ))
        .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
        .buttonStyle(RemileActionStyle())
        .task { if destructive { cancelFocused = true } }
    }

    @ViewBuilder private var actions: some View {
        Button(cancelTitle, role: .cancel, action: cancel)
            .keyboardShortcut(.cancelAction).focused($cancelFocused)
        Button(actionTitle, role: destructive ? .destructive : nil, action: confirm)
            .buttonStyle(RemileActionStyle(emphasis: destructive ? .standard : .primary))
            .keyboardShortcut(destructive ? nil : .defaultAction)
            .disabled(!canConfirm)
    }
}

struct RemileNotice: View {
    let title: String
    var message: String = ""
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            RemileDialogTitle(title)
            if !message.isEmpty { RemileDialogMessage(message) }
            RemileActionRow {
                Button("OK", action: close)
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(RemileDialogSize.margin).remileDialogSize(.confirmation)
        .onExitCommand(perform: close)
    }
}

struct RemileSaveDecision: View {
    enum Choice { case save, discard, cancel }

    let title: String
    let document: String?
    let message: String
    let saveTitle: String?
    let discardTitle: String
    let cancelTitle: String
    let defaultToSave: Bool
    let choose: (Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            RemileDialogTitle(title).fixedSize(horizontal: false, vertical: true)
            if let document, !document.isEmpty {
                Text(document).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            if !message.isEmpty { RemileDialogMessage(message) }
            RemileActionRow { actions }
        }
        .padding(RemileDialogSize.margin).remileDialogSize(saveTitle == nil ? .confirmation : .decision)
        .onExitCommand { choose(.cancel) }
    }

    @ViewBuilder private var actions: some View {
        Button(discardTitle, role: .destructive) { choose(.discard) }
            .fixedSize(horizontal: true, vertical: false)
        Button(cancelTitle, role: .cancel) { choose(.cancel) }
            .buttonStyle(RemileActionStyle(emphasis: defaultToSave && saveTitle != nil ? .standard : .primary))
            .keyboardShortcut(.cancelAction)
            .fixedSize(horizontal: true, vertical: false)
        if let saveTitle {
            Button(saveTitle) { choose(.save) }
                .buttonStyle(RemileActionStyle(emphasis: defaultToSave ? .primary : .standard))
                .keyboardShortcut(defaultToSave ? .defaultAction : nil)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

}

struct RemileDialogMessage: View {
    let text: String
    @Environment(\.workspaceVisualTheme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        if !text.isEmpty {
            ViewThatFits(in: .vertical) {
                paragraph
                ScrollView { paragraph }
            }
            .frame(maxHeight: 200)
        }
    }

    private var paragraph: some View {
        Text(text).foregroundStyle(theme.secondaryInk).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func remileNotice(_ title: String, message: Binding<String?>, when visible: Bool = true) -> some View {
        remileSheet(isPresented: Binding(get: { visible && message.wrappedValue != nil },
                                         set: { if !$0 { message.wrappedValue = nil } })) {
            RemileNotice(title: title, message: message.wrappedValue ?? "") { message.wrappedValue = nil }
        }
    }

    func remileDecision(_ title: String, isPresented: Binding<Bool>, action: String,
                        cancel: String = "Cancel", message: String, destructive: Bool = false,
                        confirm: @escaping () -> Void) -> some View {
        remileSheet(isPresented: isPresented) {
            RemilePrompt(title: title, actionTitle: action, destructive: destructive,
                         cancelTitle: cancel, cancel: { isPresented.wrappedValue = false }, confirm: {
                isPresented.wrappedValue = false
                confirm()
            }) {
                RemileDialogMessage(message)
            }
        }
    }

    func remileModal<Dialog: View>(presented: Bool, @ViewBuilder dialog: @escaping (CGSize) -> Dialog) -> some View {
        modifier(RemileModal(presented: presented, dialog: dialog))
    }
}
