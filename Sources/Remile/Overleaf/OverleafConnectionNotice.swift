import SwiftUI

struct OverleafConnectionNotice: View {
    static let key = "overleaf.connectionNotice.version"
    static let version = 1
    static func accepted(in defaults: UserDefaults = .standard) -> Bool { defaults.integer(forKey: key) == version }
    let agree: () -> Void
    let disagree: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing * 2) {
            RemileDialogTitle("Connect to Overleaf?")
            Text("remile is independent of Overleaf. Git is the default sync mode.")
            Text("Git sync can move or remove comments and tracked changes.")
            HStack {
                ExternalLink("Overleaf terms", destination: URL(string: "https://www.overleaf.com/legal")!)
                    .font(RemileType.caption).foregroundStyle(RemileStyle.accent)
                Spacer()
                Button("Cancel", action: disagree).keyboardShortcut(.cancelAction)
                Button("Connect", action: agree).keyboardShortcut(.defaultAction)
            }
        }.fixedSize(horizontal: false, vertical: true).padding(RemileControl.rowSpacing * 2)
            .remileDialogSize(.decision).background(RemileStyle.background).tint(RemileStyle.accent)
    }
}

struct OverleafLiveSyncNotice: View {
    @Binding var enabled: Bool
    var close: () -> Void = {}
    @Environment(\.workspaceVisualTheme) private var theme
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            RemileDialogTitle("Enable live sync?")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18).background(theme.toolbar)
            WorkspaceRule()
            VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                Text(OverleafLiveSyncPreference.notice)
                    .font(RemileType.callout)
                Text("We recommend Overleaf’s official Git integration.")
                    .font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk)
                HStack(spacing: RemileControl.spacing) {
                    Spacer()
                    Button("Cancel", role: .cancel, action: close)
                        .buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction)
                        .focused($cancelFocused)
                    Button("Enable live sync") { enabled = true; close() }
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                }.padding(.top, 4)
            }.padding(18)
        }
        .foregroundStyle(RemileStyle.ink)
        .remileDialogSize(.decision).fixedSize(horizontal: false, vertical: true)
        .background(theme.pane)
        .task { cancelFocused = true }
    }
}
