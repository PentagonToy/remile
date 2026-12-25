import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class SettingsTransfer: ObservableObject {
    @Published private(set) var pending: PortableSettings.Snapshot?
    @Published private(set) var message: String?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func prompt(width: CGFloat) -> some View {
        RemilePrompt(title: "Load preset?", actionTitle: "Load Preset", availableWidth: width,
                     cancel: cancel, confirm: apply) {
            Text("Applies the preset’s preferences to this Mac.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func cancel() {
        pending = nil
    }

    func apply() {
        guard let snapshot = pending else { return }
        pending = nil
        let changesPanelWidth = WorkspaceLayout.paneNames.contains { name in
            let key = WorkspaceLayout.key(name)
            guard case .number(let width) = snapshot.preferences[key] else { return false }
            return defaults.double(forKey: key) != width
        }
        do {
            try PortableSettings.apply(snapshot, to: defaults)
            message = changesPanelWidth ? "Preset loaded. Reopen workspaces to apply panel widths." : "Preset loaded."
        } catch { message = error.localizedDescription }
    }

    func preparePreset(at url: URL) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= 64_000 else { throw PortableSettings.Failure("Choose a preset smaller than 64 KB.") }
        let snapshot = try JSONDecoder().decode(PortableSettings.Snapshot.self, from: Data(contentsOf: url))
        try PortableSettings.validate(snapshot)
        pending = snapshot
        message = nil
    }

    func export() {
        let panel = NSSavePanel()
        if let path = defaults.string(forKey: StoragePaths.settingsPreference) { let url = URL(fileURLWithPath: path); panel.directoryURL = url.deletingLastPathComponent(); panel.nameFieldStringValue = url.lastPathComponent }
        else { panel.nameFieldStringValue = "remile-preset.json" }
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let snapshot = PortableSettings.snapshot(defaults)
            try PortableSettings.validate(snapshot)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snapshot).write(to: url, options: .atomic)
            defaults.set(url.path, forKey: StoragePaths.settingsPreference)
            message = "Preset saved."
        } catch { message = error.localizedDescription }
    }

    func choose() {
        let panel = NSOpenPanel()
        if let path = defaults.string(forKey: StoragePaths.settingsPreference) { panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent() }
        panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try preparePreset(at: url) }
        catch { message = error.localizedDescription }
    }
}

struct SettingsTransferView: View {
    @ObservedObject var transfer: SettingsTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            HStack {
                Button("Save preset…", action: transfer.export)
                    .remileHelp("Save appearance and editing preferences without accounts or library paths")
                Button("Load preset…", action: transfer.choose)
            }
            if let message = transfer.message {
                Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
