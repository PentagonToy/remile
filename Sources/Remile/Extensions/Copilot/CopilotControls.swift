import SwiftUI

struct CopilotConnectionView: View {
    @Environment(\.workspaceVisualTheme) private var visualTheme
    var selectCompletionOnSuccess = false
    var close: () -> Void = {}
    @AppStorage(CopilotExtension.activationPreference) private var extensionEnabled = false
    @ObservedObject private var copilot = CopilotExtension.shared
    @ObservedObject private var network = NetworkAccessState.shared
    @State private var setupAttempt = 0
    @State private var selection: CopilotFeatures = UserDefaults.standard.bool(forKey: CopilotExtension.activationPreference)
        || CopilotExtension.canReactivate() ? .configured() : []

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.rowSpacing) {
                    completionCard.frame(minWidth: 216)
                    evidenceCard.frame(minWidth: 216)
                }
                VStack(spacing: RemileControl.spacing) {
                    completionCard
                    evidenceCard
                }
            }.disabled(copilot.busy)
            if copilot.busy {
                PreferenceProgress(copilot.setupProgress)
                if let code = copilot.deviceCode {
                    SettingsHint("Paste this code on GitHub to approve the connection.")
                    HStack {
                        Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                        Button("Copy code and reopen GitHub") { copilot.reopenDeviceSignIn() }
                            .buttonStyle(RemileActionStyle(emphasis: .quiet))
                    }
                }
            } else if network.offline {
                SettingsHint("Turn off Work Offline to connect to GitHub.")
            } else if setupAttempt > 0, let message = copilot.message {
                Text(message).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true)
            } else if selection == .both && !extensionEnabled {
                SettingsHint("GitHub may ask you to sign in twice.")
            }
            HStack {
                ExternalLink("GitHub Copilot terms", destination: URL(string: "https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features#github-copilot")!)
                    .font(RemileType.small)
                Spacer()
                if extensionEnabled || CopilotExtension.canReactivate() {
                    Button("Sign out") { Task { await copilot.signOut(); close() } }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(copilot.busy || network.offline)
                }
                Button(connectionAction) { setupAttempt += 1 }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(selection.isEmpty || copilot.busy || network.offline)
            }
        }
        .font(RemileType.caption).foregroundStyle(RemileStyle.ink)
        .task(id: setupAttempt) {
            guard setupAttempt > 0 else { return }
            let usedCopilot = UserDefaults.standard.bool(forKey: CopilotExtension.preference)
            await copilot.signIn(selection)
            if !Task.isCancelled, copilot.message == nil {
                copilot.selectCompletion(copilot: selectCompletionOnSuccess || usedCopilot)
                close()
            }
        }
    }

    private var connectionAction: String {
        if setupAttempt > 0 && !copilot.busy && copilot.message != nil { return "Try again" }
        if extensionEnabled && copilot.status != .signedOut { return "Update" }
        return "Connect"
    }

    private var completionCard: some View {
        feature(.completion, "Word completion", CopilotMark().frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)) {
            HStack(spacing: 0) {
                Text("The flow ")
                Text("is turbulent").foregroundStyle(visualTheme.secondaryInk)
                Text("Tab").font(RemileType.small).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(visualTheme.pane, in: RoundedRectangle(cornerRadius: visualTheme.controlRadius))
                    .padding(.leading, 6)
            }
        }
    }

    private var evidenceCard: some View {
        feature(.evidence, "Find evidence", SymbolIcon(systemName: "sparkle.magnifyingglass")) {
            HStack(spacing: 6) {
                SymbolIcon(systemName: "text.book.closed", slot: RemileSymbol.detailSize, pointSize: RemileSymbol.detailSize)
                Text("Matching passage")
                Text("· p. 5").foregroundStyle(visualTheme.secondaryInk)
            }
        }
    }

    private func feature<Icon: View, Preview: View>(_ feature: CopilotFeatures, _ title: String,
                                        _ symbol: Icon, @ViewBuilder preview: () -> Preview) -> some View {
        let selected = selection.contains(feature)
        return Button {
            selection.formSymmetricDifference(feature)
        } label: {
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                HStack(spacing: RemileControl.spacing) {
                    symbol.foregroundStyle(selected ? visualTheme.accent : visualTheme.secondaryInk)
                        .accessibilityHidden(true)
                    Text(title).font(visualTheme.controlFont.weight(.semibold))
                    Spacer(minLength: 0)
                    PreferenceSelectionMark(selected: selected)
                }
                preview().font(RemileType.caption).lineLimit(1)
                    .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: RemileControl.toolHit + 4)
                    .background(visualTheme.field, in: RoundedRectangle(cornerRadius: visualTheme.controlRadius))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 5)
        }.buttonStyle(PreferenceChoiceStyle(selected: selected)).accessibilityLabel(title)
            .accessibilityValue(selected ? "Selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CompletionProviderIcon: View {
    enum Provider: String { case copilot, appleIntelligence, local }

    let provider: Provider
    let enabled: Bool
    @Environment(\.colorScheme) private var scheme

    // Native menus extract the image and discard SwiftUI overlays and resizing.
    private static var images: [String: NSImage] = [:]
    private var icon: NSImage {
        let key = "\(provider.rawValue)-\(enabled)-\(scheme)"
        if let cached = Self.images[key] { return cached }
        let source: NSImage?
        let size: CGFloat
        switch provider {
        case .copilot:
            source = CopilotMark.image
            size = CopilotMark.size
        case .appleIntelligence:
            let intelligence = SymbolIcon.nativeImage(systemName: "apple.intelligence", description: nil,
                                                       pointSize: RemileSymbol.appleIntelligenceSize)
            source = intelligence ?? SymbolIcon.nativeImage(systemName: "sparkles", description: nil)
            size = intelligence == nil ? RemileSymbol.size : RemileSymbol.appleIntelligenceSize
        case .local:
            source = SymbolIcon.nativeImage(systemName: "text.cursor", description: nil)
            size = RemileSymbol.size
        }
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var colour = NSColor(enabled ? RemileStyle.accent : RemileStyle.secondaryInk)
        appearance?.performAsCurrentDrawingAppearance { colour = colour.usingColorSpace(.sRGB) ?? colour }
        let ink = colour
        let drawSlash = !enabled
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            if let source {
                let scale = size / max(source.size.width, source.size.height, 1)
                let w = source.size.width * scale, h = source.size.height * scale
                source.draw(in: NSRect(x: 11 - w / 2, y: 11 - h / 2, width: w, height: h))
            }
            ink.setFill()
            rect.fill(using: .sourceIn)
            if drawSlash {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 3.5, y: 3.5))
                slash.line(to: NSPoint(x: 18.5, y: 18.5))
                slash.lineCapStyle = .round
                slash.lineWidth = 3.6
                NSGraphicsContext.current?.compositingOperation = .clear
                slash.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                ink.setStroke()
                slash.lineWidth = 1.4
                slash.stroke()
            }
            return true
        }
        image.isTemplate = false
        Self.images[key] = image
        return image
    }

    var body: some View {
        Image(nsImage: icon).renderingMode(.original)
            .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
            .contentShape(Rectangle())
    }
}

struct CopilotCompletionButton: View {
    @FocusedValue(\.workspaceHome) private var home
    @Environment(\.openSettings) private var openSettings
    @AppStorage("assistant.provider") private var assistantProvider = "Apple Intelligence"
    @AppStorage(CopilotExtension.activationPreference) private var extensionEnabled = false
    @AppStorage(CopilotFeatures.key) private var features = CopilotFeatures.both.rawValue
    @AppStorage(CopilotExtension.preference) private var copilotSelected = false
    @AppStorage(EditorAssistance.inlinePreference) private var inlineEnabled = true
    @ObservedObject private var network = NetworkAccessState.shared
    @ObservedObject private var connectivity = AIUsage.shared
    @ObservedObject private var copilot = CopilotExtension.shared

    var body: some View {
        if extensionEnabled && CopilotFeatures(rawValue: features).contains(.completion) {
            let online = connectivity.online && !network.offline
            let appleAvailable = assistantProvider != "Off" && AppleIntelligence.status().ready
            let local = appleAvailable ? "Apple Intelligence" : "Local completion"
            let provider = copilotSelected ? "GitHub Copilot" : local
            let status = !inlineEnabled ? "Off" : copilotSelected && !online ? "On · Offline · Using " + local : "On"
            let icon: CompletionProviderIcon.Provider = copilotSelected && online ? .copilot
                : appleAvailable ? .appleIntelligence : .local
            RemileCommandMenu(title: "Word completion", iconOnly: true, commands: [
                .init(title: "GitHub Copilot", checked: copilotSelected) {
                    if !CopilotRuntime.installed || copilot.status == .signedOut {
                        if let home {
                            home.reconnectCopilotCompletion = true
                            home.settingsPage = .assistant
                        } else { openSettings() }
                    } else { copilot.selectCompletion(copilot: true) }
                },
                .init(title: local, checked: !copilotSelected) { copilot.selectCompletion(copilot: false) },
                .init(title: "Word completion", checked: inlineEnabled, startsGroup: true) { inlineEnabled.toggle() }
            ]) { CompletionProviderIcon(provider: icon, enabled: inlineEnabled) }
            .accessibilityIdentifier("editor.copilotCompletion")
            .accessibilityLabel("Word completion").accessibilityValue(provider + " · " + status)
            .remileHelp("Word completion · " + provider + " · " + status)
        }
    }
}
