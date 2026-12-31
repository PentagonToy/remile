import SwiftUI

struct AIUsageSettings: View {
    @ObservedObject var usage: AIUsage
    @AppStorage("chatgpt.dailyLimit") private var dailyLimit = 100
    @AppStorage(AIUsage.copilotLimitKey) private var copilotLimit = 100
    @AppStorage(CopilotExtension.activationPreference) private var enabled = false
    @AppStorage(CopilotFeatures.key) private var features = CopilotFeatures.both.rawValue
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        let today = usage.today
        if today.copilot.requests > 0 || (enabled && CopilotFeatures(rawValue: features).contains(.evidence)) {
            PreferenceSection("GitHub Copilot usage") {
                HStack(spacing: RemileControl.spacing / 2) {
                    Text("Today on this Mac").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    PreferenceHelp("About Copilot usage", text: "Counts requests for evidence and LaTeX fixes, including failed attempts. One search may send several requests. Word completion is excluded. Tokens appear when reported. GitHub billing may differ.")
                }
                summary(today.copilot)
                let tasks = today.copilotTasks
                LabeledContent("Find evidence", value: (tasks?["evidence"]?.requests ?? 0).formatted())
                LabeledContent("LaTeX fixes", value: (tasks?["repair"]?.requests ?? 0).formatted())
                WorkspaceRule(subdued: true)
                RemileSettingsStepper(title: "Daily request limit", value: $copilotLimit, range: 5...200,
                                      formatted: copilotLimit.formatted(), step: 5)
            }
        }
        PreferenceSection("ChatGPT usage") {
            HStack(spacing: RemileControl.spacing / 2) {
                Text("Today on this Mac").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                PreferenceHelp("About ChatGPT usage", text: "Only remile requests on this Mac count towards the daily limit. Token counts appear when ChatGPT reports them.")
            }
            summary(today.chatGPT)
            if !today.chatGPTModels.isEmpty {
                DisclosureGroup("Usage by model") {
                    breakdown(today).padding(.top, RemileControl.spacing)
                }
            }
            WorkspaceRule(subdued: true)
            RemileSettingsStepper(title: "Daily request limit", value: $dailyLimit, range: 5...200,
                                  formatted: dailyLimit.formatted(), step: 5)
            if usage.paused { Button("Resume ChatGPT requests") { usage.resume() } }
            ExternalLink("ChatGPT usage & limits", destination: URL(string: "https://chatgpt.com/settings/usage")!)
        }
        .onAppear { usage.refreshDay() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in usage.refreshDay() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in usage.refreshDay() }
    }

    private func summary(_ counts: AIUsage.Counts) -> some View {
        HStack(alignment: .top, spacing: RemileControl.spacing) {
            metric("Requests", value: counts.requests)
            metric("Input tokens", value: counts.tokens?.input)
            metric("Output tokens", value: counts.tokens?.output)
        }
    }

    private func metric(_ label: String, value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(formatted(value)).font(RemileType.section).monospacedDigit()
            Text(label).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value?.formatted() ?? "Unavailable")
    }

    private func breakdown(_ today: AIUsage.Day) -> some View {
        let models = today.chatGPTModels.sorted { lhs, rhs in
            let order = lhs.value.name.localizedStandardCompare(rhs.value.name)
            return order == .orderedSame ? lhs.key < rhs.key : order == .orderedAscending
        }
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text("Model").frame(maxWidth: .infinity, alignment: .leading)
                Text("Requests")
                Text("Input")
                Text("Output")
            }
            .foregroundStyle(theme.secondaryInk)

            ForEach(models, id: \.key) { _, model in
                row(model.name, counts: model.counts)
            }
            if today.chatGPTUnattributed.requests > 0 {
                row("Unknown model", counts: today.chatGPTUnattributed)
            }
        }
        .font(RemileType.caption)
    }

    private func row(_ title: String, counts: AIUsage.Counts) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(formatted(counts.requests)).gridColumnAlignment(.trailing)
                .accessibilityLabel("Requests").accessibilityValue(counts.requests.formatted())
            Text(formatted(counts.tokens?.input)).gridColumnAlignment(.trailing)
                .accessibilityLabel("Input tokens").accessibilityValue(counts.tokens?.input.formatted() ?? "Unavailable")
            Text(formatted(counts.tokens?.output)).gridColumnAlignment(.trailing)
                .accessibilityLabel("Output tokens").accessibilityValue(counts.tokens?.output.formatted() ?? "Unavailable")
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func formatted(_ value: Int?) -> String { value?.formatted() ?? "—" }
}
