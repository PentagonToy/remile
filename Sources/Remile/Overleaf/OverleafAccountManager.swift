import SwiftUI

/// Account identity, access preferences and credentials have one home.
struct OverleafAccountManager: View {
    @ObservedObject var library: OverleafLibrary
    @Environment(\.remileDialogViewport) private var viewport
    @Environment(\.workspaceVisualTheme) private var theme
    let prepareRemoval: (URL) -> Bool
    let close: () -> Void
    @AppStorage(OverleafLiveSyncPreference.key) private var experimentalLiveSync = false
    @StateObject private var draft: Draft
    private final class Draft: ObservableObject {
        @Published var selected: UUID?
        @Published var name = ""
        @Published var newPlan: OverleafLibrary.Plan?
        @Published var newProjectAccess = false
        var adding: Bool { selected == nil }
        @Published var removing: OverleafLibrary.Account?
        @Published var showGit = false
        @Published var token = ""
        @Published var tokenSaved = false
    }
    init(library: OverleafLibrary, selected: UUID?, requestGitToken: Bool = false, prepareRemoval: @escaping (URL) -> Bool, close: @escaping () -> Void) {
        self.library = library; self.prepareRemoval = prepareRemoval; self.close = close
        let initial = Draft(); initial.selected = library.accounts.first(where: { $0.id == selected })?.id ?? library.accounts.first?.id
        initial.name = library.accounts.first(where: { $0.id == initial.selected })?.name ?? ""
        initial.showGit = requestGitToken || !OverleafLiveSyncPreference.enabled
        _draft = StateObject(wrappedValue: initial)
    }
    private var account: OverleafLibrary.Account? { library.accounts.first { $0.id == draft.selected } }
    private func localProjectCount(for id: UUID) -> Int {
        library.projects.filter { $0.profileID == id }.count
    }
    private func choose(_ id: UUID?) {
        guard id != draft.selected else { return }
        draft.selected = id
        draft.name = account?.name ?? ""
        draft.newPlan = nil
        draft.newProjectAccess = false
        draft.token = ""
        draft.tokenSaved = false
        library.error = nil
    }

    private var compact: Bool {
        guard let viewport else { return false }
        return RemileDialogSize.splitBrowser.width(in: viewport.width) < 640
    }

    private var addAccount: some View {
        Button("Add account…") { choose(nil) }
            .disabled(draft.adding)
    }

    private var accountPicker: some View {
        HStack(spacing: RemileControl.spacing) {
            RemileMenuPicker(title: "Overleaf account", value: account?.name ?? "New account",
                             selection: Binding(get: { draft.selected }, set: choose),
                             options: library.accounts.map { Optional($0.id) },
                             label: { id in library.accounts.first { $0.id == id }?.name ?? "" })
                .remileHelp(account?.name ?? "Choose an account")
            Spacer(minLength: 0)
            if !draft.adding { addAccount.fixedSize() }
        }
        .padding(.horizontal, RemileDialogSize.margin)
        .padding(.vertical, RemileControl.spacing)
        .background(theme.pane)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(library.accounts) { profile in
                        let selected = draft.selected == profile.id
                        Button { choose(profile.id) } label: {
                            Text(profile.name).font(theme.controlFont.weight(selected ? .semibold : .regular))
                                .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
                                .padding(.horizontal, RemileControl.spacing).padding(.vertical, 4)
                                .background(selected ? theme.accent.opacity(0.13) : .clear,
                                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .remileHelp(profile.name)
                    }
                }.padding(RemileControl.spacing)
            }.scrollBounceBehavior(.basedOnSize)
            addAccount.padding(RemileControl.rowSpacing)
        }.frame(width: 192).background(theme.pane)
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Overleaf accounts")
                Spacer(minLength: 0)
                if library.busy { RemileProgress().controlSize(.small) }
                Button("Close", action: close).keyboardShortcut(.cancelAction).disabled(library.busy)
            }
            HStack(spacing: 0) {
                if !compact && !library.accounts.isEmpty {
                    sidebar
                    WorkspaceRule(vertical: true)
                }
                VStack(spacing: 0) {
                    if compact && !library.accounts.isEmpty {
                        accountPicker
                        WorkspaceRule()
                    }
                    details
                }
            }.disabled(library.busy)
        }
        .remileDialogSize(.splitBrowser, height: 500)
        .font(theme.controlFont).buttonStyle(RemileActionStyle())
        .background(theme.canvas).foregroundStyle(theme.ink).tint(theme.accent)
        .interactiveDismissDisabled(library.busy)
        .remileModal(presented: draft.removing != nil) { size in
            if let account = draft.removing { removalPrompt(account, width: size.width) }
        }
        .onDisappear { draft.token = "" }
    }

    @ViewBuilder private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                if draft.adding {
                    Text("New account").font(RemileType.pageTitle).accessibilityAddTraits(.isHeader)
                }
                Grid(alignment: .leading, horizontalSpacing: RemileControl.rowSpacing, verticalSpacing: RemileControl.rowSpacing) {
                    GridRow {
                        Text("Name")
                        HStack(spacing: RemileControl.spacing) {
                            TextField("Account name", text: $draft.name).labelsHidden()
                                .modifier(PreferenceFieldStyle()).onSubmit(save)
                            if !draft.adding, draft.name != account?.name {
                                Button("Save", action: save).disabled(trimmedName.isEmpty)
                            }
                        }
                    }
                    GridRow {
                        Text("Plan")
                        planPicker
                    }
                }
                if plan.wrappedValue == .free {
                    Toggle("Access to Premium-owned projects", isOn: projectAccess)
                        .toggleStyle(RemileCheckboxStyle())
                        .remileHelp("Enable Git for projects owned by an Overleaf Premium subscriber.")
                }
                if let account {
                    if account.allowsGit {
                        WorkspaceRule()
                        gitSettings
                    } else if !experimentalLiveSync {
                        SettingsHint(OverleafLibrary.premiumHint)
                    }
                } else {
                    WorkspaceRule()
                    HStack {
                        Spacer(minLength: 0)
                        Button("Add account", action: save)
                            .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(trimmedName.isEmpty)
                    }
                }
                if let error = library.error {
                    Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(compact ? RemileDialogSize.margin : RemileControl.rowSpacing * 2)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        if let account {
            RemileActionBar {
                Text("Local projects · \(localProjectCount(for: account.id))").monospacedDigit()
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            } actions: {
                Button(role: .destructive) { draft.removing = account } label: {
                    SymbolLabel("Remove account…", systemImage: "trash")
                }.buttonStyle(RemileActionStyle(emphasis: .quiet))
            }
        }
    }

    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var plan: Binding<OverleafLibrary.Plan?> {
        guard let account else { return $draft.newPlan }
        return Binding(get: { account.plan }, set: { value in
            if let value {
                library.setPlan(value, premiumProjectAccess: account.premiumProjectAccess == true, for: account.id)
            }
        })
    }

    private var projectAccess: Binding<Bool> {
        guard let account else { return $draft.newProjectAccess }
        return Binding(get: { account.premiumProjectAccess == true }, set: {
            library.setPlan(.free, premiumProjectAccess: $0, for: account.id)
        })
    }

    private var planPicker: some View {
        let unspecified = draft.adding || plan.wrappedValue == nil
        return RemileSegmentedControl(title: "Overleaf plan", selection: plan,
                                      options: unspecified ? [nil, .free, .premium] : [.free, .premium],
                                      label: { $0?.rawValue ?? "Not set" })
            .frame(maxWidth: unspecified ? 240 : 180)
    }

    private var gitSettings: some View {
        DisclosureGroup(isExpanded: $draft.showGit) {
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                SecureField("New Git token", text: $draft.token).labelsHidden()
                    .modifier(PreferenceFieldStyle()).onSubmit(saveToken)
                    .onChange(of: draft.token) { if !draft.token.isEmpty { draft.tokenSaved = false } }
                HStack(spacing: RemileControl.spacing) {
                    ExternalLink("Get a token", destination: URL(string: "https://www.overleaf.com/user/settings")!)
                    Spacer(minLength: 0)
                    if draft.tokenSaved {
                        SymbolLabel("Saved", systemImage: "checkmark").foregroundStyle(RemileStyle.success)
                    } else {
                        Button("Save token", action: saveToken)
                            .disabled(draft.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }.padding(.top, RemileControl.spacing)
        } label: {
            Text(experimentalLiveSync ? "Git token" : "Git token for downloads and sync").font(theme.panelHeadingFont)
        }.remileHelp(RemileHints.overleafToken)
    }

    private func removalPrompt(_ account: OverleafLibrary.Account, width: CGFloat) -> some View {
        let count = localProjectCount(for: account.id)
        let detail = switch count {
        case 0: "Removes the saved sign-in on this Mac."
        case 1: "Deletes one local project, its history and unpublished edits. The online project stays on Overleaf."
        default: "Deletes \(count) local projects, their history and unpublished edits. Online projects stay on Overleaf."
        }
        return RemilePrompt(title: "Remove ‘\(account.name)’?", actionTitle: "Remove account", availableWidth: width,
                            destructive: true, canConfirm: !library.busy, cancel: { draft.removing = nil },
                            confirm: { removeAccount(account.id) }) {
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func removeAccount(_ id: UUID) {
        draft.removing = nil
        Task {
            guard await library.removeAccount(id, prepare: prepareRemoval) else { return }
            choose(library.accounts.first?.id)
        }
    }

    private func saveToken() {
        guard let account, !draft.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if library.saveAccount(name: account.name, token: draft.token) != nil { draft.token = ""; draft.tokenSaved = true }
    }
    private func save() {
        guard !trimmedName.isEmpty, !library.busy else { return }
        if draft.adding {
            let name = trimmedName
            guard !library.accounts.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { library.error = "An account already uses this name."; return }
            if let saved = library.saveAccount(name: name, token: "", plan: draft.newPlan,
                                               premiumProjectAccess: draft.newPlan == .free ? draft.newProjectAccess : nil) {
                choose(saved.id)
                draft.showGit = true
            }
        } else if let id = draft.selected, library.renameAccount(id, to: trimmedName) {
            draft.name = trimmedName
        }
    }
}

struct OverleafProjectTokenPrompt: View {
    let account: String
    let connect: (String) -> Void
    @RemileDismiss private var dismiss
    @FocusState private var tokenFocused: Bool
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RemileDialogTitle("Connect to Overleaf")
            Text("Add a Git token for \(account) to open its projects in remile.")
                .font(RemileType.control).foregroundStyle(RemileStyle.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Git token", text: $token)
                .modifier(PreferenceFieldStyle())
                .focused($tokenFocused)
                .onSubmit(submit)
            HStack {
                ExternalLink("Get a token", destination: URL(string: "https://www.overleaf.com/user/settings")!)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect", action: submit)
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).remileDialogSize(.form)
        .font(RemileType.control).buttonStyle(RemileActionStyle())
        .background(RemileStyle.background).foregroundStyle(RemileStyle.ink).tint(RemileStyle.accent)
        .onAppear { tokenFocused = true }
    }

    private func submit() {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        token = ""
        connect(value)
    }
}
