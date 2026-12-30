import AppKit
import SwiftUI

/// sRGB identity and semantic colours shared by workspaces and AppKit controls.
enum RemileStyle {
    static let slate = rgb(0x202C35)
    static let paper = rgb(0xF3EFE7)
    static let gold = rgb(0x926B32)
    static let amber = rgb(0xD6B777)
    static let sage = rgb(0x87AD99)
    static let navy = NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(0xA6B3BB) : rgb(0x566873)
    }

    static var background: Color { WorkspaceVisualTheme.current.canvas }
    static var surface: Color { WorkspaceVisualTheme.current.surface }
    static var sidebar: Color { WorkspaceVisualTheme.current.pane }
    static var editorBar: Color { WorkspaceVisualTheme.current.toolbar }
    static var ink: Color { WorkspaceVisualTheme.current.ink }
    static var secondaryInk: Color { WorkspaceVisualTheme.current.secondaryInk }
    static var accent: Color { WorkspaceVisualTheme.current.accent }
    static var onAccent: Color { WorkspaceVisualTheme.current.onAccent }
    static let success = adaptive(RemilePalette.success)
    static let deletion = adaptive(RemilePalette.deletion)
    static let warning = adaptive(RemilePalette.warning)
    static var brand: Color { accent }
    static let sourceLinked = adaptive(RemilePalette.source)
    static var sourceUnverified: Color { ink.opacity(0.5) }

    static var sidebarSelection: Color { ink.opacity(0.13) }

    static func divider(_ contrast: ColorSchemeContrast) -> Color {
        ink.opacity(contrast == .increased ? 0.45 : 0.10)
    }

    static func canvas(dark: Bool, theme: WorkspaceVisualTheme = .retro) -> NSColor {
        rgb(theme.canvasPair.value(dark: dark))
    }
    static func editorBar(dark: Bool) -> NSColor { rgb(RemilePalette.header.value(dark: dark)) }
    static func text(dark: Bool) -> NSColor { rgb(RemilePalette.ink.value(dark: dark)) }
    static func secondaryText(dark: Bool) -> NSColor { rgb(RemilePalette.secondaryInk.value(dark: dark)) }
    static func sourceTarget(dark: Bool) -> NSColor { rgb(RemilePalette.source.value(dark: dark)) }
    static func brass(dark: Bool) -> NSColor { rgb(RemilePalette.accent.value(dark: dark)) }
    static var sourceOnPaper: NSColor { rgb(RemilePalette.source.light) }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func adaptive(_ pair: RemilePalette.Pair) -> Color { Color(nsColor: adaptiveNSColor(pair)) }

    static func adaptiveNSColor(_ pair: RemilePalette.Pair) -> NSColor {
        let lightColor = rgb(pair.light), darkColor = rgb(pair.dark)
        return NSColor(name: nil) {
            $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }
}

enum WorkspaceVisualTheme: String, CaseIterable {
    case retro = "Retro"
    case pop = "Pop"

    static let preference = "appearance.workspaceTheme"
    static let defaultTheme: Self = .retro

    static func stored(_ value: String?) -> Self? {
        guard let value else { return nil }
        return value == "Modern" ? .pop : Self(rawValue: value)
    }

    static var current: Self { stored(UserDefaults.standard.string(forKey: preference)) ?? defaultTheme }

    var canvasPair: RemilePalette.Pair { self == .retro ? RemilePalette.canvas : RemilePalette.popCanvas }
    var inkPair: RemilePalette.Pair { self == .retro ? RemilePalette.ink : RemilePalette.popInk }

    var canvas: Color { RemileStyle.adaptive(canvasPair) }
    var navigation: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.retroNavigation : RemilePalette.popNavigation) }
    var toolbar: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.retroToolbar : RemilePalette.popToolbar) }
    var pane: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.sidebar : RemilePalette.popPane) }
    var field: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.retroField : RemilePalette.popField) }
    var surface: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.surface : RemilePalette.popSurface) }
    var ink: Color { RemileStyle.adaptive(inkPair) }
    var secondaryInk: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.secondaryInk : RemilePalette.popSecondaryInk) }
    var accent: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.accent : RemilePalette.popAccent) }
    var onAccent: Color { RemileStyle.adaptive(self == .retro ? RemilePalette.onAccent : RemilePalette.popOnAccent) }
    var navigationInk: Color { self == .retro ? ink : RemileStyle.adaptive(RemilePalette.popNavigationInk) }
    var primaryFill: Color { self == .retro ? accent : RemileStyle.adaptive(RemilePalette.popGold) }
    var primaryInk: Color { self == .retro ? onAccent : RemileStyle.adaptive(RemilePalette.popOnColor) }
    // Match the faces by cap height and mixed-case ink height.
    var controlPointSize: CGFloat { self == .retro ? 13.75 : RemileType.controlPointSize }
    var controlFont: Font { self == .retro ? .system(size: controlPointSize, design: .monospaced) : RemileType.control }
    var panelHeadingFont: Font { controlFont.weight(.semibold) }
    var dialogHeadingFont: Font { self == .retro ? .system(size: 16.75, weight: .semibold, design: .monospaced) : RemileType.heading }
    var controlRadius: CGFloat { self == .retro ? 2 : 4 }
    var cardRadius: CGFloat { self == .retro ? controlRadius : 6 }
}

/// Pop uses a firm printed edge and an unblurred offset on raised surfaces.
enum RemilePop {
    static let edge = RemileStyle.adaptive(RemilePalette.popEdge)
    static let shadow = RemileStyle.adaptive(RemilePalette.popShadow)
    static let homeCanvas = RemileStyle.adaptive(RemilePalette.popHomeCanvas)
    static let onCobalt = RemileStyle.adaptive(RemilePalette.popOnCobalt)
    static let headline = RemileStyle.adaptive(RemilePalette.popHeadline)
}

extension View {
    @ViewBuilder func popFrame(_ enabled: Bool = true, radius: CGFloat, depth: CGFloat = 0,
                               pressed: Bool = false) -> some View {
        if enabled {
            let frame = RoundedRectangle(cornerRadius: radius)
            clipShape(frame)
                .overlay {
                    frame.strokeBorder(RemilePop.edge, lineWidth: 1.5).allowsHitTesting(false)
                }
                .offset(x: pressed ? depth : 0, y: pressed ? depth : 0)
                .background {
                    if depth > 0 {
                        frame.fill(RemilePop.shadow).offset(x: depth, y: depth).allowsHitTesting(false)
                    }
                }
        } else {
            self
        }
    }
}

private struct WorkspaceVisualThemeKey: EnvironmentKey {
    static let defaultValue = WorkspaceVisualTheme.defaultTheme
}

extension EnvironmentValues {
    var workspaceVisualTheme: WorkspaceVisualTheme {
        get { self[WorkspaceVisualThemeKey.self] }
        set { self[WorkspaceVisualThemeKey.self] = newValue }
    }
}

enum ReaderAppearance: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"
    static let preference = "reader.appearance"
    var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
    static func apply(_ value: String) {
        switch Self(rawValue: value) ?? .system {
        case .system: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Page transitions animate the outer surface, not initial layouts inside it.
struct RemileNavigationContent: ViewModifier {
    func body(content: Content) -> some View {
        content.transaction { $0.animation = nil }
    }
}

struct ReaderAppearanceModifier: ViewModifier {
    @AppStorage(ReaderAppearance.preference) private var appearance = ReaderAppearance.system.rawValue
    @AppStorage(WorkspaceVisualTheme.preference) private var workspaceTheme = WorkspaceVisualTheme.defaultTheme.rawValue
    @RemileMotionDisabled private var reduceMotion
    func body(content: Content) -> some View {
        let theme = WorkspaceVisualTheme.stored(workspaceTheme) ?? .defaultTheme
        content.environment(\.workspaceVisualTheme, theme)
            .tint(theme.accent).foregroundStyle(theme.ink).font(RemileType.control)
            .buttonStyle(RemileActionStyle()).labelStyle(SymbolLabelStyle()).controlSize(.regular)
            .transaction { transaction in
                if reduceMotion { transaction.animation = nil; transaction.disablesAnimations = true }
            }
            .onAppear { ReaderAppearance.apply(appearance) }
            .onChange(of: appearance) { _, value in ReaderAppearance.apply(value) }
    }
}

enum RemileArtwork {
    private static var cache: [String: NSImage] = [:]
    private static func directory(_ kind: String) -> String {
        switch kind {
        case "icon": return "brand/icons"
        case "wordmark": return "brand/wordmarks"
        case "lighthouse", "harbour", "harbour-focus", "cobalt-home", "cobalt-sidebar", "cobalt-harbour",
             "cobalt-home-beam", "cobalt-sidebar-beam", "cobalt-harbour-beam": return "brand/scenes"
        default: return "brand/banners"
        }
    }
    static func image(_ kind: String, dark: Bool) -> NSImage? {
        let name = "remile_\(kind)_\(dark ? "dark" : "light")" + (kind == "icon" ? "_rounded" : "")
        if let image = cache[name] { return image }
        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let urls = [Bundle.main.resourceURL?.appendingPathComponent("Brand/\(name).svg"),
                    sourceRoot.appendingPathComponent("others/\(directory(kind))/\(name).svg")]
        guard let image = urls.compactMap({ $0 }).compactMap({ NSImage(contentsOf: $0) }).first else { return nil }
        cache[name] = image
        return image
    }
}


enum RemileType {
    static let controlPointSize: CGFloat = 14
    static let control = Font.system(size: controlPointSize)
    static let section = Font.system(size: 14, weight: .semibold)
    static let windowTitle = Font.system(size: 20, weight: .semibold)
    static let body = Font.system(size: 16)
    static let caption = Font.system(size: 14)
    static let small = Font.system(size: 13)
    static let callout = Font.system(size: 15)
    static let heading = Font.system(size: 17, weight: .semibold)
    static let pageTitle = Font.system(size: 24, weight: .semibold, design: .serif)
    static let documentTitle = Font.system(size: 17, weight: .semibold, design: .serif)
    static let entryTitle = Font.system(size: 15, weight: .semibold, design: .serif)
}

enum RemileRadius {
    static let control: CGFloat = 6
    static let card: CGFloat = 10
    static let grip: CGFloat = 3
}

enum PageFit {
    case page, width, height

    func scale(width: CGFloat, height: CGFloat) -> CGFloat {
        switch self {
        case .page: min(width, height)
        case .width: width
        case .height: height
        }
    }
}

struct RemilePressStyle: ButtonStyle {
    @RemileMotionDisabled private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: configuration.isPressed)
    }
}


enum DocumentTone {
    static func accent(pdf: Bool) -> Color { pdf ? RemileStyle.accent : RemileStyle.ink }
    static func surface(pdf: Bool) -> Color { pdf ? RemileStyle.surface : RemileStyle.sidebar }
}

struct RemileToolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileMotionDisabled private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(theme.controlFont).imageScale(.medium).symbolRenderingMode(.monochrome).frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit).contentShape(.interaction, Rectangle())
            .background(configuration.isPressed ? RemileStyle.ink.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .modifier(RemilePointerFeedback())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: configuration.isPressed)
    }
}

/// Editing controls share the toolbar hit area without shrinking their glyphs.
struct RemileCompactToolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.workspaceVisualTheme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(theme.controlFont).imageScale(.medium).symbolRenderingMode(.monochrome).frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit).contentShape(Rectangle())
            .background(configuration.isPressed ? RemileStyle.ink.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .modifier(RemilePointerFeedback())
            .opacity(enabled ? 1 : 0.4)
    }
}

enum RemileBrand {
    static let tagline = "Across time, a few words find you here."

    static func period(in theme: WorkspaceVisualTheme) -> Text {
        Text(".").foregroundColor(theme == .pop ? RemilePop.headline : theme.accent)
    }

    static func wordmark(in theme: WorkspaceVisualTheme) -> Text {
        Text("remile\(period(in: theme))")
            .font(.system(size: 17, weight: .semibold, design: .serif))
    }
}

/// A quiet hint that wraps within its settings card.
struct SettingsHint: View {
    let text: String
    @Environment(\.workspaceVisualTheme) private var theme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(RemileType.caption).foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Place keyboard focus above the controls, clear of tab markers and document content.
struct WorkspaceFocusBar: View {
    let focused: Bool
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        theme.toolbar
            .overlay {
                if focused { RemileStyle.accent.opacity(contrast == .increased ? 0.22 : 0.12) }
            }
            .overlay(alignment: .top) {
                if focused {
                    Rectangle().fill(RemileStyle.accent)
                        .frame(height: contrast == .increased ? 3 : 2)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
