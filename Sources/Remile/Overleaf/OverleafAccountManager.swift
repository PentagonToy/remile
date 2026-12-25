import SwiftUI

/// Account identity, access preferences and credentials have one home.
struct OverleafAccountManager: View {
    @ObservedObject var library: OverleafLibrary
    let prepareRemoval: (URL) -> Bool
    let close: () -> Void
    @AppStorage(OverleafLiveSyncPreference.key) private var experimentalLiveSync = false
    @StateObject private var draft: Draft
    private final class Draft: ObservableObject {
        @Published var selected: UUID?
        @Published var name = ""
        @Published var adding = false
        @Published var signIn = false
        @Published var removing: OverleafLibrary.Account?
        @Published var showGit = false
        @Published var token = ""
        @Published var tokenSaved = false
    }
    init(library: OverleafLibrary, selected: UUID?, requestGitToken: Bool = false, prepareRemoval: @escaping (URL) -> Bool, close: @escaping () -> Void) {
        self.library = library; self.prepareRemoval = prepareRemoval; self.close = close
        let initial = Draft(); initial.selected = library.accounts.first(where: { $0.id == selected })?.id ?? library.accounts.first?.id
        initial.name = library.accounts.first(where: { $0.id == initial.selected })?.name ?? ""
        initial.adding = library.accounts.isEmpty; initial.showGit = requestGitToken || !OverleafLiveSyncPreference.enabled
        _draft = StateObject(wrappedValue: initial)
    }
    private var account: OverleafLibrary.Account? { library.accounts.first { $0.id == draft.selected } }
    private func localProjectCount(for id: UUID) -> Int {
        library.projects.filter { $0.profileID == id }.count
    }
    private func choose(_ id: UUID) {
        draft.adding = false; draft.selected = id; draft.name = library.accounts.first { $0.id == id }?.name ?? ""
        draft.token = ""; draft.tokenSaved = false; library.error = nil
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                RemileDialogTitle("Overleaf accounts")
                Spacer()
                if library.busy { RemileProgress().controlSize(.small) }
                Button("Close", action: close).keyboardShortcut(.cancelAction).disabled(library.busy)
            }.padding(20)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(library.accounts) { account in
                                Button { choose(account.id) } label: {
                                    Text(account.name).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                        .background(draft.selected == account.id ? RemileStyle.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: RemileRadius.control)).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityValue(draft.selected == account.id ? "Selected" : "")
                            }
                        }.scrollContentGutter()
                    }
                    Button { draft.adding = true; draft.selected = nil; draft.name = ""; draft.token = ""; library.error = nil } label: { SymbolLabel("Add account", systemImage: "plus") }
                }.padding(14).frame(width: 174).background(RemileStyle.sidebar)
                Divider()
                VStack(spacing: 0) {
                    Form {
                        Section("Account") {
                            HStack(spacing: 8) {
                                Text("Name").frame(width: 60, alignment: .leading)
                                TextField("Account name", text: $draft.name).labelsHidden().multilineTextAlignment(.leading).modifier(PreferenceFieldStyle()).onSubmit(save)
                                if !draft.adding { Button("Save", action: save).disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.name == account?.name) }
                            }
                            if let account {
                                HStack {
                                    Text("Local projects")
                                    Spacer()
                                    Text(localProjectCount(for: account.id).formatted()).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                        if let account {
                            Section("Access") {
                                HStack {
                                    Text("Plan"); Spacer()
                                    RemileSegmentedControl(title: "Overleaf plan", selection: Binding<OverleafLibrary.Plan?>(get: { account.plan }, set: { if let plan = $0 { library.setPlan(plan, premiumProjectAccess: account.premiumProjectAccess == true, for: account.id) } }), options: account.plan == nil ? [nil, .free, .premium] : [.free, .premium], label: { $0?.rawValue ?? "Choose" }).frame(width: account.plan == nil ? 240 : 180)
                                }
                                if account.plan == .free {
                                    Toggle("Access to Premium-owned projects", isOn: Binding(get: { account.premiumProjectAccess == true }, set: { library.setPlan(.free, premiumProjectAccess: $0, for: account.id) }))
                                        .toggleStyle(RemileCheckboxStyle()).remileHelp("Enable Git for projects owned by an Overleaf Premium subscriber.")
                                }
                                Text(experimentalLiveSync ? "Sign in to open projects with live sync." : "Sign in to browse projects. Use a Git token to download and sync them.").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                if account.allowsGit {
                                    DisclosureGroup("Git token", isExpanded: $draft.showGit) {
                                        VStack(alignment: .leading, spacing: 12) {
                                            SecureField("New Git token", text: $draft.token).labelsHidden().modifier(PreferenceFieldStyle()).onSubmit(saveToken)
                                            HStack {
                                                ExternalLink("Get a token", destination: URL(string: "https://www.overleaf.com/user/settings")!)
                                                Spacer()
                                                if draft.tokenSaved { SymbolLabel("Saved", systemImage: "checkmark").foregroundStyle(RemileStyle.success) }
                                                Button("Save token", action: saveToken).disabled(draft.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                            }
                                        }.padding(.leading, 18).padding(.top, 10)
                                    }.remileHelp(RemileHints.overleafToken)
                                }
                            }
                        } else {
                            Section { Button("Add account", action: save).buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                        }
                        if let error = library.error { Section { Text(error).font(RemileType.small).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true) } }
                    }.formStyle(.grouped).scrollContentBackground(.hidden)
                    if let account {
                        Divider()
                        HStack {
                            Button(role: .destructive) { draft.removing = account } label: { SymbolLabel("Remove account…", systemImage: "trash") }
                            Spacer()
                        }.padding(.horizontal, 20).padding(.vertical, 12)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.disabled(library.busy)
        }.frame(width: 680, height: 500).font(RemileType.control).buttonStyle(RemileActionStyle()).controlSize(.regular)
            .background(RemileStyle.background).foregroundStyle(RemileStyle.ink).tint(RemileStyle.accent)
            .interactiveDismissDisabled(library.busy)
            .remileSheet(isPresented: $draft.signIn) { if let id = draft.selected { OverleafSignIn(profile: id) { draft.signIn = false } } }
            .remileModal(presented: draft.removing != nil) { size in
                if let account = draft.removing { removalPrompt(account, width: size.width) }
            }
            .onDisappear { draft.token = "" }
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
            if let first = library.accounts.first {
                choose(first.id)
            } else {
                draft.selected = nil
                draft.name = ""
                draft.adding = true
            }
        }
    }

    private func saveToken() {
        guard let account, !draft.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if library.saveAccount(name: account.name, token: draft.token) != nil { draft.token = ""; draft.tokenSaved = true }
    }
    private func save() {
        if draft.adding {
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !library.accounts.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { library.error = "An account already uses this name."; return }
            if let saved = library.saveAccount(name: name, token: "", plan: .premium) { choose(saved.id); draft.showGit = true }
        } else if let id = draft.selected { _ = library.renameAccount(id, to: draft.name) }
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
        .padding(22).frame(width: 420)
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
