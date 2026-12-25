import SwiftUI

struct AIUsageSettings: View {
    @ObservedObject var usage: AIUsage
    @AppStorage("chatgpt.dailyLimit") private var dailyLimit = 100
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        let today = usage.today
        PreferenceSection("Usage") {
            HStack(spacing: RemileControl.spacing / 2) {
                Text("Today on this Mac").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                PreferenceHelp("About AI usage", text: "Totals cover requests from remile today. Token counts use the values reported by each provider. Use the account links for plan limits and Cloudflare Neuron usage.")
            }
            summary(today.total)
            WorkspaceRule(subdued: true)
            breakdown(today)
            WorkspaceRule(subdued: true)
            RemileSettingsStepper(title: "Daily ChatGPT request limit", value: $dailyLimit, range: 5...200,
                                  formatted: dailyLimit.formatted(), step: 5)
            if usage.paused { Button("Resume ChatGPT requests") { usage.resume() } }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.spacing) { accountLinks }
                VStack(alignment: .leading, spacing: RemileControl.spacing) { accountLinks }
            }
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
                Text("Provider / model").frame(maxWidth: .infinity, alignment: .leading)
                Text("Requests")
                Text("Input")
                Text("Output")
            }
            .foregroundStyle(theme.secondaryInk)

            row("ChatGPT", counts: today.chatGPT, subtotal: true)
            ForEach(models, id: \.key) { _, model in
                row(model.name, counts: model.counts)
            }
            if today.chatGPTUnattributed.requests > 0 {
                row("Unknown model", counts: today.chatGPTUnattributed)
            }
            WorkspaceRule(subdued: true).gridCellUnsizedAxes(.horizontal)
            row("Cloudflare Workers AI", counts: today.workersAI, subtotal: true, model: GemmaRepair.modelName)
        }
        .font(RemileType.caption)
    }

    private func row(_ title: String, counts: AIUsage.Counts, subtotal: Bool = false, model: String? = nil) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let model {
                    Text(model).fontWeight(.regular).foregroundStyle(theme.secondaryInk)
                }
            }
            .padding(.leading, subtotal ? 0 : RemileControl.spacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(formatted(counts.requests)).gridColumnAlignment(.trailing)
                .accessibilityLabel("Requests").accessibilityValue(counts.requests.formatted())
            Text(formatted(counts.tokens?.input)).gridColumnAlignment(.trailing)
                .accessibilityLabel("Input tokens").accessibilityValue(counts.tokens?.input.formatted() ?? "Unavailable")
            Text(formatted(counts.tokens?.output)).gridColumnAlignment(.trailing)
                .accessibilityLabel("Output tokens").accessibilityValue(counts.tokens?.output.formatted() ?? "Unavailable")
        }
        .fontWeight(subtotal ? .semibold : .regular)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var accountLinks: some View {
        ExternalLink("ChatGPT usage & limits", destination: URL(string: "https://chatgpt.com/settings/usage")!)
        ExternalLink("Cloudflare dashboard", destination: URL(string: "https://dash.cloudflare.com/?to=/:account/ai/workers-ai")!)
    }

    private func formatted(_ value: Int?) -> String { value?.formatted() ?? "—" }
}
