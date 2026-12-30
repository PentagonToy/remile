import SwiftUI

/// The same AI controls are used in Settings and the toolbar sheet.
struct ChatGPTSettings: View {
    var showsHeading = true
    var refreshModelsOnAppear = true
    @ObservedObject private var connection = ChatGPTConnection.shared
    @ObservedObject private var usage = AIUsage.shared
    @ObservedObject private var network = NetworkAccessState.shared
    @ObservedObject private var copilot = CopilotExtension.shared
    @ObservedObject private var gemma = GemmaRepair.shared
    @RemileDismiss private var dismiss
    @AppStorage("assistant.provider") private var provider = "Apple Intelligence"
    @AppStorage(AIConfiguration.fallbackPreference) private var fallback = true
    @AppStorage(AIConfiguration.writingPreference) private var writing = true
    @AppStorage("chatgpt.grammar") private var grammar = true
    @AppStorage(CopilotExtension.activationPreference) private var copilotEnabled = false
    @AppStorage(CopilotFeatures.key) private var copilotFeatures = CopilotFeatures.both.rawValue
    @AppStorage(CopilotExtension.evidencePreference) private var copilotEvidence = false
    @AppStorage(CopilotExtension.preference) private var copilotCompletion = false
    @AppStorage(AIConfiguration.evidencePreference) private var evidenceEnabled = false
    @AppStorage(EditorAssistance.inlinePreference) private var inlineEnabled = true
    @AppStorage(TeXRepairProvider.preference) private var repair = TeXRepairProvider.manual
    @State private var showsCopilot: Bool
    @State private var chatGPTExpanded = false
    @StateObject private var historyClear: AssistantHistoryClear
    private let hostsHistoryPrompt: Bool
    private let reconnectCopilotCompletion: Bool
    private var deviceReady: Bool { AppleIntelligence.status().ready }
    private var canConnect: Bool { usage.online && !network.offline }

    init(showsHeading: Bool = true, refreshModelsOnAppear: Bool = true, reconnectCopilotCompletion: Bool = false,
         historyClear: AssistantHistoryClear? = nil) {
        self.showsHeading = showsHeading
        self.refreshModelsOnAppear = refreshModelsOnAppear
        self.reconnectCopilotCompletion = reconnectCopilotCompletion
        hostsHistoryPrompt = historyClear == nil
        _historyClear = StateObject(wrappedValue: historyClear ?? AssistantHistoryClear())
        _showsCopilot = State(initialValue: reconnectCopilotCompletion)
    }

    var body: some View {
        settings.remileModal(presented: hostsHistoryPrompt && historyClear.presented) { size in
            historyClear.prompt(width: size.width)
        }
    }

    @ViewBuilder private var settings: some View {
        if showsHeading {
            VStack(spacing: 0) {
                HStack {
                    Text("AI").font(RemileType.heading).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.vertical, 12)
                content
            }
            .font(RemileType.control).buttonStyle(RemileActionStyle()).smoothScrolling()
            .remileDialogSize(.management, height: 560).background(RemileStyle.background).presentationBackground(RemileStyle.background)
            .modifier(NetworkAccessScope())
        } else { content }
    }

    private var content: some View {
        PreferencePage {
            PreferenceSection("Connections") {
                DisclosureGroup(isExpanded: $chatGPTExpanded) {
                    VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                        connectionControls
                        if connection.connected { connectionDetails }
                    }.padding(.top, RemileControl.spacing)
                } label: {
                    LabeledContent("ChatGPT", value: chatGPTStatus)
                }
                WorkspaceRule(subdued: true)
                copilotConnection
                WorkspaceRule(subdued: true)
                WorkersAIConnectionSettings()
            }
            PreferenceSection("AI assistance") {
                askControls
                WorkspaceRule(subdued: true)
                evidenceControls
                WorkspaceRule(subdued: true)
                completionControls
                WorkspaceRule(subdued: true)
                LabeledContent("LaTeX repair") {
                    RemileMenuPicker(title: "LaTeX repair", value: repair.rawValue, selection: $repair,
                                     options: TeXRepairProvider.allCases, label: { $0.rawValue })
                }
                if repair == .gemma {
                    if let message = gemma.quotaMessage {
                        SettingsHint(message)
                    } else if !gemma.saved {
                        SettingsHint("Connect Cloudflare Workers AI above to request a fix.")
                    }
                } else if repair == .chatGPT && !connection.connected {
                    SettingsHint("Connect ChatGPT above to request a fix.")
                }
            }
            AIUsageSettings(usage: usage)
            PreferenceSection {
                DisclosureGroup("Writing suggestions") {
                    VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                        Toggle("Writing suggestions", isOn: $writing)
                        Toggle("Grammar suggestions", isOn: $grammar).disabled(!writing)
                    }.padding(.top, RemileControl.spacing).disabled(provider == AIConfiguration.Mode.manual.rawValue)
                }
                WorkspaceRule(subdued: true)
                AssistantHistorySettings(historyClear: historyClear)
            }
        }
        .task(id: shouldLoadModels) {
            if shouldLoadModels, connection.models.isEmpty { await connection.loadModels() }
        }
    }

    private var copilotConnection: some View {
        let configured = copilotEnabled || CopilotExtension.canReactivate()
        let status: String
        if copilot.busy { status = "Connecting…" }
        else if !configured { status = "Not connected" }
        else if !copilotEnabled { status = "Paused" }
        else if copilot.status == .signedOut && CopilotFeatures(rawValue: copilotFeatures).contains(.completion) { status = "Sign in again" }
        else { status = "Connected" }
        return DisclosureGroup(isExpanded: $showsCopilot) {
            if showsCopilot {
                CopilotConnectionView(selectCompletionOnSuccess: reconnectCopilotCompletion) { showsCopilot = false }
                    .padding(.top, RemileControl.spacing)
            }
        } label: {
            LabeledContent("GitHub Copilot", value: status)
        }
    }

    private var askControls: some View {
        let selection = Binding(get: { AIConfiguration.Mode(rawValue: provider) ?? .device }, set: { provider = $0.rawValue })
        let modes = AIConfiguration.Mode.allCases.filter { $0 != .device || deviceReady || selection.wrappedValue == .device }
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            LabeledContent {
                RemileMenuPicker(title: "Ask & writing", value: selection.wrappedValue.label,
                                 selection: selection, options: modes, label: { $0.label })
            } label: {
                HStack(spacing: RemileControl.spacing / 2) {
                    Text("Ask & writing")
                    if selection.wrappedValue == .gpt {
                        PreferenceHelp("ChatGPT and document privacy", text: "ChatGPT receives your questions and relevant document content when you use Ask or request writing suggestions.")
                    }
                }
            }
            if selection.wrappedValue == .device && !deviceReady {
                SettingsHint(AppleIntelligence.status().message)
            } else if selection.wrappedValue == .gpt {
                if network.offline {
                    SettingsHint(fallback && deviceReady ? "Offline · Apple Intelligence fallback" : "Offline · ChatGPT unavailable")
                }
                Toggle("Apple Intelligence fallback", isOn: $fallback).disabled(!deviceReady)
            }
        }
    }

    private var evidenceControls: some View {
        let canUseCopilot = copilotEnabled && CopilotFeatures(rawValue: copilotFeatures).contains(.evidence)
        let selection = Binding(get: {
            guard evidenceEnabled else { return "Off" }
            return canUseCopilot && copilotEvidence ? "GitHub Copilot" : "ChatGPT"
        }, set: { value in
            copilotEvidence = value == "GitHub Copilot"
            evidenceEnabled = value != "Off"
        })
        return LabeledContent("Find evidence") {
            RemileMenuPicker(title: "Find evidence", value: selection.wrappedValue, selection: selection,
                             options: canUseCopilot ? ["Off", "ChatGPT", "GitHub Copilot"] : ["Off", "ChatGPT"], label: { $0 })
        }
    }

    private var completionControls: some View {
        let canUseCopilot = copilotEnabled && CopilotFeatures(rawValue: copilotFeatures).contains(.completion)
        let local = deviceReady && provider != AIConfiguration.Mode.manual.rawValue ? "Apple Intelligence" : "Local completion"
        let selection = Binding(get: {
            guard inlineEnabled else { return "Off" }
            return canUseCopilot && copilotCompletion ? "GitHub Copilot" : local
        }, set: { value in
            inlineEnabled = value != "Off"
            if value != "Off" { copilot.selectCompletion(copilot: value == "GitHub Copilot") }
        })
        return LabeledContent("Word completion") {
            RemileMenuPicker(title: "Word completion", value: selection.wrappedValue, selection: selection,
                             options: canUseCopilot ? ["Off", local, "GitHub Copilot"] : ["Off", local], label: { $0 })
        }
    }

    private var chatGPTStatus: String {
        if connection.busy { return "Connecting…" }
        if connection.needsSignIn { return "Sign in again" }
        if connection.credentialUnavailable { return "Locked" }
        return connection.connected ? "Connected" : "Not connected"
    }
    private var shouldLoadModels: Bool {
        refreshModelsOnAppear && chatGPTExpanded && connection.connected && !connection.needsSignIn && canConnect
    }
    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if connection.busy {
                PreferenceProgress("Finish sign-in in your browser")
                Button("Cancel") { connection.cancelSignIn() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if !connection.connected || connection.needsSignIn {
                Button(action: connection.startSignIn) {
                    ExternalLinkLabel(connection.needsSignIn ? "Sign in to ChatGPT again" : "Continue with ChatGPT")
                }.accessibilityHint("Opens sign-in in your browser").disabled(!canConnect)
            } else {
                if connection.credentialUnavailable {
                    if connection.unlocking {
                        PreferenceProgress("Unlocking ChatGPT…")
                    } else {
                        Button("Unlock ChatGPT") { Task { await connection.unlock() } }.disabled(!canConnect)
                    }
                } else if !connection.models.isEmpty {
                    LabeledContent("Model") {
                        let name = connection.models.first { $0.id == connection.model }?.name ?? "Choose a model"
                        RemileMenuPicker(title: "Model", value: name, selection: Binding(get: { connection.model }, set: connection.selectModel),
                                         options: connection.models.map(\.id), label: { id in
                                             connection.models.first { $0.id == id }?.name ?? id
                                         })
                    }
                } else if connection.loadingModels {
                    PreferenceProgress("Loading ChatGPT models…")
                }
            }
            if let error = connection.error { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
        }
    }
    private var connectionDetails: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            if !connection.name.isEmpty {
                LabeledContent("Account", value: connection.name)
            }
            HStack {
                Button("Refresh models") { Task { await connection.loadModels() } }
                    .disabled(!canConnect || connection.credentialUnavailable || connection.needsSignIn || connection.loadingModels || connection.busy)
                Spacer()
                Button("Disconnect") { connection.disconnect() }.disabled(connection.busy || connection.unlocking)
            }
        }
    }
}
