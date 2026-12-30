import SwiftUI

struct SearchWaitingView: View {
    @Environment(\.workspaceVisualTheme) private var theme
    var startedAt = Date()
    var message: String? = nil
    var evidenceStage: HomeModel.EvidenceStage? = nil
    var evidenceProvider = "ChatGPT"
    var stop: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            if let evidenceStage {
                Text("Finding evidence").font(theme.dialogHeadingFont)
                evidenceSteps(evidenceStage)
                HStack(spacing: 20) {
                    elapsed
                    if let stop { Button("Stop search", action: stop).buttonStyle(RemileActionStyle()) }
                }.padding(.top, 8)
            } else {
                RemileProgress().controlSize(.small).accessibilityHidden(true)
                Text(message ?? "Searching…")
                    .font(RemileType.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                elapsed
                if let stop { Button("Stop search", action: stop).buttonStyle(RemileActionStyle()) }
            }
        }.frame(maxWidth: 460).padding(24)
    }

    private var elapsed: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { tick in
            Text("\(max(0, tick.date.timeIntervalSince(startedAt)), specifier: "%.0f") s elapsed")
                .font(RemileType.caption).monospacedDigit().foregroundStyle(theme.secondaryInk)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func evidenceSteps(_ stage: HomeModel.EvidenceStage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if stage == .connecting { evidenceRow("Connecting to GitHub Copilot…", state: .active) }
            evidenceRow("Plan search with \(evidenceProvider)", state: stage == .planning ? .active : stage == .connecting ? .pending : .complete)
            evidenceRow("Find relevant passages", state: stage == .finding ? .active : stage == .connecting || stage == .planning ? .pending : .complete)
            switch stage {
            case .checking(let checked, let total):
                evidenceRow("Check with \(evidenceProvider) · \(checked) of \(total)", state: .active)
            case .connecting, .planning, .finding:
                evidenceRow("Check with \(evidenceProvider)", state: .pending)
            }
        }
        .font(theme.controlFont).monospacedDigit()
        .frame(maxWidth: 360, alignment: .leading)
        .padding(.top, 6)
    }

    private enum StepState { case pending, active, complete }

    private func evidenceRow(_ title: String, state: StepState) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                switch state {
                case .active: RemileProgress().controlSize(.small)
                case .complete, .pending: Color.clear
                }
            }
            .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
            .foregroundStyle(state == .active ? theme.accent : theme.secondaryInk)
            Text(title).foregroundStyle(state == .active ? theme.ink : theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if state != .active {
                Text(state == .complete ? "Done" : "Waiting").font(RemileType.caption)
                    .foregroundStyle(theme.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(state == .complete ? "complete" : state == .active ? "in progress" : "waiting")")
    }
}
