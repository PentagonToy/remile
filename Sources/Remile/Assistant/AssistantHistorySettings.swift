import SwiftUI

@MainActor final class AssistantHistoryClear: ObservableObject {
    @Published var presented = false
    @Published var message: String?
    @Published private(set) var clearing = false

    func clear() {
        guard presented, !clearing else { return }
        presented = false
        clearing = true
        message = nil
        AssistantHistory.clearAll { [self] result in
            clearing = false
            switch result {
            case .success: message = "History cleared."
            case .failure: message = "Unable to clear Ask history."
            }
        }
    }

    func prompt(width: CGFloat) -> some View {
        RemilePrompt(title: "Clear Ask history?", actionTitle: "Clear History", availableWidth: width,
                     destructive: true, cancel: { self.presented = false }, confirm: clear) {
            Text("Removes all Ask conversations from this Mac.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AssistantHistorySettings: View {
    @AppStorage(AssistantResponseDetail.preference) private var detail = AssistantResponseDetail.mid.rawValue
    @AppStorage(AssistantHistoryRetention.preference) private var retention = AssistantHistoryRetention.days30.rawValue
    @ObservedObject var historyClear: AssistantHistoryClear
    var body: some View {
        DisclosureGroup("Responses & history") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Answer detail").foregroundStyle(RemileStyle.secondaryInk)
                RemileSegmentedControl(title: "Answer detail", selection: $detail,
                                       options: AssistantResponseDetail.allCases.map(\.rawValue), label: { $0 })
                LabeledContent("Keep conversations") {
                    let value = (AssistantHistoryRetention(rawValue: retention) ?? .days30).label
                    RemileMenuPicker(title: "Keep conversations", value: value, selection: $retention,
                                     options: AssistantHistoryRetention.allCases.map(\.rawValue),
                                     label: { AssistantHistoryRetention(rawValue: $0)?.label ?? "" })
                }.onChange(of: retention) {
                    AssistantHistory.applyRetention { result in
                        switch result {
                        case .success: historyClear.message = nil
                        case .failure: historyClear.message = "Unable to update Ask history."
                        }
                    }
                }
                HStack {
                    Text("Saved on this Mac").foregroundStyle(RemileStyle.secondaryInk)
                    Spacer()
                    Button("Clear History…", role: .destructive) { historyClear.presented = true }
                        .disabled(historyClear.clearing)
                }
                if let message = historyClear.message {
                    Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                }
            }.padding(.top, 10).padding(.leading, 18)
        }
    }
}
