import SwiftUI

// Native menu labels can discard SwiftUI sizing and tint.
private func menuImage(_ source: NSImage, size: CGFloat, dark: Bool) -> NSImage {
    let colour = RemileStyle.text(dark: dark)
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        source.draw(in: rect)
        colour.setFill()
        rect.fill(using: .sourceIn)
        return true
    }
    image.isTemplate = false
    return image
}

struct GPTMark: View {
    @Environment(\.colorScheme) private var scheme
    private static let source: NSImage = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let urls = [Bundle.main.resourceURL?.appendingPathComponent("Brand/chatgpt.svg"), root.appendingPathComponent("others/symbols/providers/chatgpt.svg")]
        return urls.compactMap { $0 }.compactMap { NSImage(contentsOf: $0) }.first ?? NSImage()
    }()
    private static let light = menuImage(source, size: 17, dark: false)
    private static let dark = menuImage(source, size: 17, dark: true)
    var body: some View {
        Image(nsImage: scheme == .dark ? Self.dark : Self.light).renderingMode(.original).resizable().scaledToFit().frame(width: 17, height: 17)
            .accessibilityLabel("ChatGPT")
    }
}
struct CopilotMark: View {
    static let size: CGFloat = 18
    static let image: NSImage = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let urls = [Bundle.main.resourceURL?.appendingPathComponent("Brand/copilot-bot.svg"),
                    root.appendingPathComponent("others/symbols/providers/copilot-bot.svg")]
        return urls.compactMap { $0 }.compactMap { NSImage(contentsOf: $0) }.first ?? NSImage()
    }()

    var body: some View {
        Image(nsImage: Self.image).renderingMode(.template).resizable().scaledToFit()
            .frame(width: Self.size, height: Self.size).accessibilityHidden(true)
    }
}

struct EvidenceProviderButton: View {
    @Environment(\.colorScheme) private var scheme
    private static let lightBot = menuImage(CopilotMark.image, size: CopilotMark.size, dark: false)
    private static let darkBot = menuImage(CopilotMark.image, size: CopilotMark.size, dark: true)
    let copilotActive: Bool
    @Binding var copilotEvidence: Bool
    @Binding var evidenceEnabled: Bool
    private var selected: Binding<Bool> {
        Binding(get: { copilotActive && copilotEvidence }, set: { copilotEvidence = copilotActive && $0 })
    }

    var body: some View {
        let name = !evidenceEnabled ? "Off" : selected.wrappedValue ? "GitHub Copilot" : "ChatGPT"
        RemileCommandMenu(title: "Find evidence provider", iconOnly: true, commands: [
            .init(title: "Off", checked: !evidenceEnabled) { evidenceEnabled = false },
            .init(title: "ChatGPT", checked: evidenceEnabled && !selected.wrappedValue) {
                selected.wrappedValue = false
                evidenceEnabled = true
            }
        ] + (copilotActive ? [
            .init(title: "GitHub Copilot", checked: evidenceEnabled && selected.wrappedValue) {
                selected.wrappedValue = true
                evidenceEnabled = true
            }
        ] : [])) {
            if !evidenceEnabled {
                SymbolIcon(systemName: "sparkle.magnifyingglass").foregroundStyle(RemileStyle.secondaryInk)
            } else if selected.wrappedValue {
                Image(nsImage: scheme == .dark ? Self.darkBot : Self.lightBot).renderingMode(.original)
            } else { GPTMark() }
        }
        .remileHelp("Find evidence · " + name)
        .accessibilityLabel("Find evidence provider").accessibilityValue(name)
    }
}

struct AIProviderButton: View {
    var title: String? = nil
    @AppStorage("assistant.provider") private var provider = "Apple Intelligence"
    @ObservedObject private var network = NetworkAccessState.shared
    @AppStorage(AIConfiguration.fallbackPreference) private var fallback = true
    @ObservedObject private var usage = AIUsage.shared
    @ObservedObject private var connection = ChatGPTConnection.shared
    @StateObject private var state = Presentation()
    private final class Presentation: ObservableObject { @Published var settings = false }
    var body: some View {
        RemileCommandMenu(title: title ?? "AI provider", iconOnly: title == nil, commands: providerCommands) {
            if let title { Text(title) }
            else { AIProviderSymbol() }
        }
            .remileHelp(hint).accessibilityValue(provider == "ChatGPT" && fallback && AppleIntelligence.status().ready && usage.reason != nil ? (usage.needsConnection ? "ChatGPT · connection needed" : "Apple Intelligence · automatic fallback") : provider == "Off" ? "Manual · AI off" : provider)
            .remileSheet(isPresented: $state.settings) { ChatGPTSettings() }
    }
    private var providerCommands: [RemileMenuCommand] {
        let localReady = AppleIntelligence.status().ready
        var commands: [RemileMenuCommand] = [
            .init(title: "Apple Intelligence", checked: provider == "Apple Intelligence", enabled: localReady) { provider = "Apple Intelligence" },
            .init(title: "ChatGPT", checked: provider == "ChatGPT") { provider = "ChatGPT" },
            .init(title: "Off", checked: provider == "Off") { provider = "Off" }
        ]
        if provider == "ChatGPT", let reason = usage.reason {
            commands.append(.init(title: reason, enabled: false, startsGroup: true, action: {}))
            if fallback && localReady {
                commands.append(.init(title: "Using Apple Intelligence on this Mac", enabled: false, action: {}))
            }
        }
        if usage.reconnecting {
            commands.append(.init(title: "Try ChatGPT again") { usage.retryConnection() })
        }
        commands.append(.init(title: "AI settings", startsGroup: true) { state.settings = true })
        return commands
    }

    private var hint: String {
        if provider == "ChatGPT", (!fallback || !AppleIntelligence.status().ready), let reason = usage.reason { return "ChatGPT · " + reason + (fallback ? ". Apple Intelligence is unavailable on this Mac." : ". Automatic fallback is off.") }
        if provider == "ChatGPT", usage.needsConnection { return "ChatGPT · " + (usage.reason ?? "Connect in AI settings") + ". The dot means the connection needs attention. Using this Mac until ready." }
        if provider == "ChatGPT", let reason = usage.reason { return "Apple Intelligence · " + reason + ". The dot means automatic fallback. ChatGPT returns when available. Click to choose AI." }
        if provider == "ChatGPT" { return "ChatGPT · click to choose AI. " + RemileHints.chatGPTPlan }
        return provider == "Off" ? "Choose an AI provider" : "Apple Intelligence · runs on this Mac. Click to choose AI."
    }
}
struct AIProviderSymbol: View {
    @AppStorage("assistant.provider") private var provider = "Apple Intelligence"
    @ObservedObject private var network = NetworkAccessState.shared
    @AppStorage(AIConfiguration.fallbackPreference) private var fallback = true
    @ObservedObject private var usage = AIUsage.shared
    @ObservedObject private var connection = ChatGPTConnection.shared
    var body: some View {
        Group {
            if provider == "ChatGPT" && (!fallback || !AppleIntelligence.status().ready || usage.showsGPTMark) { GPTMark() }
            else { SymbolIcon(systemName: provider == "Off" ? "pencil.tip" : "sparkles", pointSize: 15) }
        }.frame(width: 22, height: 22, alignment: .center).foregroundStyle(RemileStyle.accent)
            .overlay(alignment: .topTrailing) { if provider == "ChatGPT" && usage.reason != nil { Circle().fill(RemileStyle.warning).frame(width: 5, height: 5).overlay(Circle().stroke(RemileStyle.background, lineWidth: 1)).offset(x: 3, y: -2).accessibilityHidden(true) } }
            .opacity(provider == "Off" ? 0.7 : 1)
    }
}
extension AssistantEngine {
    static var selected: Self {
        switch UserDefaults.standard.string(forKey: "assistant.provider") ?? "Apple Intelligence" {
        case "ChatGPT": return .chatGPT
        case "Off": return Self(status: { (false, "AI off") }, respond: { _, _, _ in throw ChatGPTIdentity.Failure("AI off") })
        default: return .onDevice
        }
    }
}

struct AISettingsRow: View {
    @StateObject private var state = Presentation()
    private final class Presentation: ObservableObject { @Published var presented = false }
    var body: some View {
        Button { state.presented = true } label: { HStack { AIProviderSymbol().frame(width: 24, height: 24); Text("AI & writing suggestions"); Spacer(); SymbolIcon(systemName: "chevron.right") }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).contentShape(Rectangle()) }.buttonStyle(.plain).remileHelp("Choose AI, writing suggestions and usage limits").remileSheet(isPresented: $state.presented) { ChatGPTSettings() }
    }
}
