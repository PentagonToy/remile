import SwiftUI

struct SurfSettings: View {
    @AppStorage("surf.library") private var library = SurfLibrary.none
    @AppStorage("surf.resolver") private var customResolver = ""
    @AppStorage("surf.institutionName") private var institutionName = ""
    @ObservedObject private var network = NetworkAccessState.shared
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var changingLibrary = false
    @State private var editingLibraryAddress = false
    @State private var institutionDraft = ""
    @State private var librarySuggestions: [SurfLibraryDirectory.Entry] = []
    @State private var findingLibraries = false
    @State private var librarySearchMessage: String?
    @State private var removingLibrary = false

    private var editingLibrary: Bool { library == .none || changingLibrary }
    private var searchID: String? {
        guard editingLibrary, !editingLibraryAddress else { return nil }
        return (network.offline ? "offline:" : "online:") + institutionDraft
    }

    var body: some View {
        PreferencePage {
            PreferenceSection("Library access") {
                if editingLibrary {
                    libraryFields
                } else {
                    savedLibrary
                }
            }
            OpenAlexSettings()
        }
        .task(id: searchID) { await suggestLibraries() }
    }

    @ViewBuilder private var savedLibrary: some View {
        let address = library.savedAddress(customResolver)
        let host = URL(string: address)?.host() ?? ""
        Text(institutionName.isEmpty ? host : institutionName)
            .font(theme.controlFont.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        if removingLibrary {
            SettingsHint("Remove this library from Surf on this Mac?")
            HStack {
                Button("Keep library") { removingLibrary = false }
                Button("Remove library", role: .destructive) { saveLibrary("") }
            }
        } else {
            if !institutionName.isEmpty { SettingsHint(host) }
            HStack(spacing: RemileControl.spacing) {
                Button("Change library…") {
                    changingLibrary = true
                    editingLibraryAddress = institutionName.isEmpty
                    institutionDraft = editingLibraryAddress ? address : ""
                }
                Button("Remove…", role: .destructive) { removingLibrary = true }
                    .accessibilityLabel("Remove library")
            }
        }
    }

    @ViewBuilder private var libraryFields: some View {
        if editingLibraryAddress {
            TextField("https://", text: $institutionDraft)
                .modifier(PreferenceFieldStyle()).accessibilityLabel("Library address")
                .onSubmit { saveLibrary(institutionDraft) }
            SettingsHint("Enter the HTTPS address your library provides for EZproxy, OpenAthens or OpenURL.")
        } else {
            TextField("Institution name or domain", text: $institutionDraft)
                .modifier(PreferenceFieldStyle()).accessibilityLabel("Institution name or domain")
                .onSubmit {
                    if librarySuggestions.count == 1, let entry = librarySuggestions.first {
                        saveLibrary(entry.url, name: entry.name)
                    }
                }
            if !librarySuggestions.isEmpty {
                librarySuggestionList
            } else if findingLibraries {
                RemileProgress("Finding institutions…")
            } else if let librarySearchMessage {
                SettingsHint(librarySearchMessage)
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RemileControl.spacing) { libraryActions }
            VStack(alignment: .leading, spacing: RemileControl.spacing) { libraryActions }
        }
    }

    @ViewBuilder private var libraryActions: some View {
        Button(editingLibraryAddress ? "Find institution" : "Use library address") {
            clearResults()
            editingLibraryAddress.toggle()
        }.fixedSize()
        if changingLibrary {
            Button("Cancel") { clearResults(); changingLibrary = false }.fixedSize()
        }
        if editingLibraryAddress {
            Button("Save library") { saveLibrary(institutionDraft) }
                .buttonStyle(RemileActionStyle(emphasis: .primary)).fixedSize()
                .disabled(!SurfLibrary.validResolver(institutionDraft))
        }
    }

    private func clearResults() {
        institutionDraft = ""
        librarySuggestions = []
        librarySearchMessage = nil
        findingLibraries = false
    }

    private func saveLibrary(_ input: String, name: String = "") {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard removingLibrary || SurfLibrary.validResolver(address) else { return }
        customResolver = address
        library = SurfLibrary.connection(for: address)
        institutionName = name
        clearResults()
        removingLibrary = false
        changingLibrary = false
        editingLibraryAddress = false
    }

    private var librarySuggestionList: some View {
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return VStack(spacing: 0) {
            ForEach(librarySuggestions) { entry in
                Button { saveLibrary(entry.url, name: entry.name) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).lineLimit(2)
                            Text(entry.displayHost).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: RemileControl.spacing)
                        Text(entry.connectionLabel).font(RemileType.caption)
                            .foregroundStyle(theme.secondaryInk).fixedSize()
                    }
                    .padding(.horizontal, RemileControl.rowSpacing).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                .accessibilityHint("Saves this library for Surf.")
                .accessibilityLabel([entry.name, entry.connectionLabel, entry.displayHost, entry.country].compactMap { $0 }.joined(separator: ", "))
                if entry.id != librarySuggestions.last?.id { WorkspaceRule(subdued: true) }
            }
        }
        .background(theme.field, in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(theme == .pop ? RemilePop.edge : theme.ink.opacity(0.38),
                               lineWidth: theme == .pop ? 1.5 : 1).allowsHitTesting(false)
        }
    }

    private func suggestLibraries() async {
        guard editingLibrary, !editingLibraryAddress else { return }
        let input = institutionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        librarySuggestions = []
        findingLibraries = false
        librarySearchMessage = nil
        if SurfLibrary.validResolver(input) {
            editingLibraryAddress = true
            return
        }
        guard let name = SurfLibraryDirectory.searchTerm(input) else { return }
        librarySuggestions = SurfLibraryDirectory.localMatches(name)
        guard !network.offline else {
            librarySearchMessage = "Offline. Enter a library address or reconnect to search more institutions."
            return
        }
        findingLibraries = true
        do {
            try await Task.sleep(for: .milliseconds(260))
            let matches = await SurfLibraryDirectory.shared.matches(name)
            guard !Task.isCancelled, editingLibrary, !editingLibraryAddress,
                  institutionDraft.trimmingCharacters(in: .whitespacesAndNewlines) == input else { return }
            librarySuggestions = matches.entries
            findingLibraries = false
            librarySearchMessage = matches.incomplete
                ? "Directory unavailable. Try again or enter your library address."
                : "No match. Try another name or enter your library address."
        } catch { }
    }
}

private struct OpenAlexSettings: View {
    @State private var saved: Bool? = false
    @State private var draft = ""
    @State private var removing = false
    @State private var error: String?

    var body: some View {
        PreferenceSection("OpenAlex") {
            SettingsHint("Used when other PDF sources fail. Previews and downloads may use your OpenAlex allowance or incur charges.")
            if let saved {
                if removing {
                    SettingsHint("Remove the saved key from Keychain and stop OpenAlex downloads?")
                    HStack {
                        Button("Keep key") { removing = false; error = nil }
                        Button("Remove key", role: .destructive) { updateKey() }
                    }
                } else if saved {
                    LabeledContent("API key", value: "Saved in Keychain")
                    Button("Remove key…", role: .destructive) { removing = true }
                } else {
                    SecureField("API key (optional)", text: $draft)
                        .modifier(PreferenceFieldStyle()).accessibilityLabel("OpenAlex API key")
                        .accessibilityHint("Saved in Keychain on this Mac.")
                        .onChange(of: draft) { error = nil }
                        .onSubmit { if !draft.isEmpty { updateKey() } }
                    HStack(spacing: RemileControl.spacing) {
                        ExternalLink("Get an API key", destination: URL(string: "https://openalex.org/users")!)
                        Spacer(minLength: RemileControl.spacing)
                        Button("Save to Keychain") { updateKey() }
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } else {
                SettingsHint("Keychain is unavailable. Unlock it and reopen Surf settings.")
            }
            if let error {
                Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { saved = SurfOpenAlexKey.isSaved() }
    }

    private func updateKey() {
        do {
            if removing { try SurfOpenAlexKey.remove() }
            else { try SurfOpenAlexKey.save(draft) }
            saved = !removing
            draft = ""
            removing = false
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
