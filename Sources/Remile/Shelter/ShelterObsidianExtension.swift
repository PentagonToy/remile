import SwiftUI

struct ShelterObsidianExtension: View {
    @AppStorage(ShelterStorage.vaultPreference) private var vaultPath = ""
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var changing = false
    @State private var error: String?
    @State private var suggestion: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.rowSpacing) {
                    summary
                    Spacer(minLength: RemileControl.spacing)
                    actions
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    summary
                    actions
                }
            }
            .disabled(changing)
            if let error {
                Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26 + RemileControl.rowSpacing)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 62)
        .task {
            let result = await Task.detached(priority: .utility) { ObsidianVaultDiscovery.suggestedVault() }.value
            if !Task.isCancelled { suggestion = result }
        }
    }

    private var summary: some View {
        HStack(spacing: RemileControl.rowSpacing) {
            ActionArtwork(.vaultStone, slot: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text("Obsidian").font(theme.controlFont.weight(.semibold)).fixedSize()
                Text(detail).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    .lineLimit(1).remileHelp(vaultPath.isEmpty ? detail : vaultPath)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: RemileControl.spacing) {
            if changing {
                DeferredProgress { RemileProgress().controlSize(.small).accessibilityLabel("Connecting vault") }
            }
            if !vaultPath.isEmpty {
                Button("Disconnect", action: disconnect)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet))
            } else if let suggestion {
                Button("Connect") { connect(suggestion) }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .remileHelp(suggestion.path)
            }
            Button(vaultPath.isEmpty ? "Choose vault…" : "Change vault…", action: choose)
                .buttonStyle(RemileActionStyle(emphasis: vaultPath.isEmpty && suggestion == nil ? .primary : .standard))
        }
        .fixedSize()
    }

    private var detail: String {
        if !vaultPath.isEmpty { return URL(fileURLWithPath: vaultPath).lastPathComponent + " / remile" }
        if let suggestion { return "Suggested vault · " + suggestion.lastPathComponent }
        return "Open Shelter notes in Obsidian."
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = "Shelter will write notes in the remile folder inside this vault."
        panel.prompt = "Choose vault"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = ShelterStorage.linkedVault() ?? suggestion
        panel.begin { result in
            if result == .OK, let selected = panel.url { connect(selected) }
        }
    }

    private func connect(_ selected: URL) {
        error = nil
        guard flushShelter() else { return }
        changing = true
        Task {
            defer { changing = false }
            do {
                let vault = try await Task.detached(priority: .userInitiated) {
                    try ShelterStorage.prepareLink(to: selected)
                }.value
                vaultPath = vault.path
                NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func disconnect() {
        error = nil
        guard flushShelter() else { return }
        vaultPath = ""
        NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
    }

    private func flushShelter() -> Bool {
        let vaults = RemileWindows.shared.models.map(\.shelter)
        for vault in vaults { vault.reader.flushTextAutosave() }
        guard !vaults.contains(where: { $0.isOperating || $0.reader.dirty }) else {
            error = "Finish your current Shelter edits before changing vaults."
            return false
        }
        return true
    }
}
