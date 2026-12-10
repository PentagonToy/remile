import AppKit
import SwiftUI

/// sRGB identity and semantic colours shared by workspaces and AppKit controls.
enum RemileStyle {
    static let slate = rgb(0x202C35)
    static let paper = rgb(0xF3EFE7)
    static let ivory = rgb(0xF3EADB)
    static let gold = rgb(0x926B32)
    static let amber = rgb(0xD6B777)
    static let sage = rgb(0x87AD99)
    static let navy = NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(0xA6B3BB) : rgb(0x566873)
    }

    private static let canvasColors: (light: UInt32, dark: UInt32) = (0xECE6DB, 0x1B222B)
    private static let textColors: (light: UInt32, dark: UInt32) = (0x263645, 0xF3EADB)
    private static let editorBarColors: (light: UInt32, dark: UInt32) = (0xE8E1D5, 0x202A35)

    static let background = adaptive(light: canvasColors.light, dark: canvasColors.dark)
    static let surface = adaptive(light: 0xF3EDE2, dark: 0x242E39)
    static let sidebar = adaptive(light: 0xE4DDD1, dark: 0x151C24)
    static let editorBar = adaptive(light: editorBarColors.light, dark: editorBarColors.dark)
    static let ink = adaptive(light: textColors.light, dark: textColors.dark)
    static let secondaryInk = adaptive(light: 0x52616D, dark: 0xB4C0CA)
    static let accent = adaptive(light: 0x805B24, dark: 0xD6B777)
    static let onAccent = adaptive(light: 0xFFF4DC, dark: 0x202C35)
    static let success = adaptive(light: 0x3B7059, dark: 0x87AD99)
    static let deletion = adaptive(light: 0xB03838, dark: 0xE87A75)
    static let warning = adaptive(light: 0x9E541F, dark: 0xD4945C)
    static let brand = accent
    static let sourceLinked = accent
    static let sourceUnverified = ink.opacity(0.5)

    static let sidebarSelection = ink.opacity(0.13)

    static func divider(_ contrast: ColorSchemeContrast) -> Color {
        ink.opacity(contrast == .increased ? 0.45 : 0.10)
    }

    static func canvas(dark: Bool) -> NSColor { rgb(dark ? canvasColors.dark : canvasColors.light) }
    static func editorBar(dark: Bool) -> NSColor { rgb(dark ? editorBarColors.dark : editorBarColors.light) }
    static func text(dark: Bool) -> NSColor { rgb(dark ? textColors.dark : textColors.light) }
    static func canvasCSS(dark: Bool) -> String { String(format: "#%06X", dark ? canvasColors.dark : canvasColors.light) }
    static func textCSS(dark: Bool) -> String { String(format: "#%06X", dark ? textColors.dark : textColors.light) }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        let lightColor = rgb(light), darkColor = rgb(dark)
        return Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        })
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
    @AppStorage(AnimationPolicy.preference) private var animations = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.preferredColorScheme((ReaderAppearance(rawValue: appearance) ?? .system).scheme)
            .tint(RemileStyle.accent).foregroundStyle(RemileStyle.ink).font(RemileType.control)
            .buttonStyle(RemileActionStyle()).labelStyle(SymbolLabelStyle()).controlSize(.regular)
            .transaction { transaction in
                if !animations || reduceMotion { transaction.animation = nil; transaction.disablesAnimations = true }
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
        case "lighthouse", "harbour", "harbour-focus": return "brand/scenes"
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
    static let control = Font.system(size: 14)
    static let section = Font.system(size: 14, weight: .semibold)
    static let windowTitle = Font.system(size: 20, weight: .semibold)
    static let body = Font.system(size: 16)
    static let caption = Font.system(size: 14)
    static let small = Font.system(size: 13)
    static let callout = Font.system(size: 15)
    static let heading = Font.system(size: 17, weight: .semibold)
}

enum RemileRadius {
    static let control: CGFloat = 6
    static let card: CGFloat = 10
    static let grip: CGFloat = 3
}

enum RemileMotion {
    static let feedback = Animation.easeOut(duration: 0.12)
    static let disclosure = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.18)
    static let panel = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.24)
    static let navigation = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.22)
    static let tour = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.6)

    // Expensive outgoing document views can dismantle immediately.
    static let arrival = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(RemileType.control).imageScale(.medium).symbolRenderingMode(.monochrome).frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit).contentShape(.interaction, Rectangle())
            .background(configuration.isPressed ? RemileStyle.ink.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: RemileRadius.control))
            .modifier(RemilePointerFeedback())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: configuration.isPressed)
    }
}

/// Editing controls share the toolbar hit area without shrinking their glyphs.
struct RemileCompactToolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(RemileType.control).imageScale(.medium).symbolRenderingMode(.monochrome).frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit).contentShape(Rectangle())
            .background(configuration.isPressed ? RemileStyle.ink.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: RemileRadius.control))
            .modifier(RemilePointerFeedback())
            .opacity(enabled ? 1 : 0.4)
    }
}

/// Shared brand wording for the guide, tour and editor sidebar.
enum RemileBrand { static let tagline = "Across time, a few words find you here." }

/// A quiet hint that wraps within its settings card.
struct SettingsHint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(RemileType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
