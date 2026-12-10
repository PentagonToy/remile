import SwiftUI

struct CopilotExtensionCard: View {
    @State private var showsConnection = false
    @AppStorage(CopilotExtension.activationPreference) private var enabled = false

    var body: some View {
        HStack(spacing: RemileControl.spacing) {
            Button { showsConnection = true } label: {
                SymbolLabel("GitHub Copilot", systemImage: "paperplane")
                    .font(RemileType.heading)
                    .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!enabled).remileHelp("Manage GitHub Copilot")
            Toggle("GitHub Copilot", isOn: Binding(get: { enabled }, set: { value in
                if value { showsConnection = true }
                else { CopilotExtension.shared.setActivated(false) }
            }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Enable GitHub Copilot")
                .accessibilityIdentifier("extensions.copilot.toggle")
        }
        .padding(RemileControl.rowSpacing * 2).frame(maxWidth: .infinity, alignment: .leading)
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.card))
        .sheet(isPresented: $showsConnection) { CopilotConnectionView() }
    }
}

struct CopilotConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CopilotExtension.activationPreference) private var extensionEnabled = false
    @ObservedObject private var copilot = CopilotExtension.shared
    @ObservedObject private var network = NetworkAccessState.shared
    @State private var setupAttempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SymbolLabel("GitHub Copilot", systemImage: "paperplane").font(RemileType.heading)
                Spacer()
                Button(extensionEnabled ? "Done" : "Cancel") { dismiss() }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
            }
            Text("Complete the word you’re typing in Markdown and LaTeX.")
                .font(RemileType.callout)
            Text("While Copilot is on, nearby text from the active document is sent to GitHub.")
                .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            if let code = copilot.deviceCode {
                Text("Paste this code on GitHub to finish connecting.").font(RemileType.caption)
                Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button("Copy code and reopen GitHub") { copilot.reopenDeviceSignIn() }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet))
                    if !copilot.busy {
                        Button("Try again") { setupAttempt += 1 }
                    }
                }
                .disabled(network.offline)
            } else if copilot.status == .ready && extensionEnabled {
                HStack {
                    Text("Connected").font(RemileType.caption).foregroundStyle(RemileStyle.success)
                    Spacer()
                    Button("Sign out") { Task { await copilot.signOut() } }
                        .disabled(copilot.busy || network.offline)
                }
            } else if !copilot.busy {
                Button("Connect to GitHub") { setupAttempt += 1 }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(network.offline)
            }
            if copilot.busy {
                HStack(spacing: RemileControl.spacing) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(copilot.deviceCode == nil ? "Connecting to GitHub…" : "Waiting for GitHub approval…")
                        .font(RemileType.caption)
                }
            }
            if let message = copilot.message {
                Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
            }
            if network.offline { Text("Turn off Work Offline to connect to GitHub.").font(RemileType.caption) }
            Link("GitHub Copilot terms", destination: URL(string: "https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features#github-copilot")!)
                .font(RemileType.caption)
        }.padding(20).frame(width: 440).background(RemileStyle.background)
            .task { if extensionEnabled && !network.offline { await copilot.checkConnection() } }
            .task(id: setupAttempt) { if setupAttempt > 0 { await copilot.signIn() } }
    }
}

struct CopilotCompletionButton: View {
    @AppStorage(CopilotExtension.activationPreference) private var extensionEnabled = false
    @AppStorage(CopilotExtension.preference) private var copilotSelected = false
    @AppStorage(EditorAssistance.inlinePreference) private var inlineEnabled = true
    @ObservedObject private var network = NetworkAccessState.shared
    @ObservedObject private var connectivity = AIUsage.shared
    @ObservedObject private var copilot = CopilotExtension.shared
    @State private var showsConnection = false

    var body: some View {
        if extensionEnabled {
            let selected = copilotSelected && inlineEnabled
            let online = connectivity.online && !network.offline
            let fallback = AppleIntelligence.status().ready ? "Apple Intelligence offline" : "Local completion offline"
            let status = selected ? (online ? "On" : fallback) : "Off"
            Button {
                if copilotSelected && !inlineEnabled { inlineEnabled = true }
                else if !copilotSelected && (!CopilotRuntime.installed || copilot.status == .signedOut) {
                    showsConnection = true
                } else { copilot.toggleCompletion() }
            } label: {
                SymbolIcon(systemName: "paperplane")
                    .foregroundStyle(selected && online ? RemileStyle.accent : RemileStyle.secondaryInk)
                    .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RemileCompactToolStyle())
            .accessibilityIdentifier("editor.copilotCompletion")
            .accessibilityLabel("GitHub Copilot word completion").accessibilityValue(status)
            .remileHelp("GitHub Copilot word completion · " + status)
            .sheet(isPresented: $showsConnection) { CopilotConnectionView() }
        }
    }
}
