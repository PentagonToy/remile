import SwiftUI

struct WorkersAIConnectionSettings: View {
    @ObservedObject private var gemma = GemmaRepair.shared
    @State private var account = ""
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                if gemma.saved {
                    LabeledContent("Model", value: GemmaRepair.modelName)
                    if let message = gemma.quotaMessage { SettingsHint(message) }
                    Button("Disconnect", action: disconnect).disabled(gemma.busy)
                } else {
                    TextField("Account ID", text: $account).modifier(PreferenceFieldStyle())
                        .accessibilityLabel("Cloudflare Account ID")
                    HStack(spacing: RemileControl.spacing / 2) {
                        SecureField("Workers AI API token", text: $token).modifier(PreferenceFieldStyle())
                            .accessibilityLabel("Cloudflare Workers AI API token")
                        PreferenceHelp("Cloudflare token and usage limits", text: "Use a token with Workers AI permissions. remile stores it in Keychain. Workers Free pauses at its daily Neuron limit.")
                    }
                    SettingsHint("Workers Paid may incur charges.")
                    HStack {
                        ExternalLink("Get account details", destination: URL(string: "https://developers.cloudflare.com/workers-ai/get-started/rest-api/#1-get-api-token-and-account-id")!)
                        Spacer(minLength: RemileControl.spacing)
                        Button("Save Connection", action: save)
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                            .disabled(account.isEmpty || token.isEmpty)
                    }
                }
                if let error {
                    Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.top, RemileControl.spacing)
        } label: {
            LabeledContent("Cloudflare Workers AI", value: gemma.saved ? "Saved" : "Not connected")
        }
    }

    private func save() {
        do {
            try gemma.save(account: account, token: token)
            account = ""
            token = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func disconnect() {
        do {
            try gemma.disconnect()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
