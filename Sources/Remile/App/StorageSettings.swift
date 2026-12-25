import SwiftUI
import AppKit

struct StorageSettings: View {
    @AppStorage(StorageLocation.pendingPreference) private var pendingPath = ""
    @AppStorage(StoragePaths.pendingReferencePreference) private var pendingReference = ""
    @AppStorage(StoragePaths.pendingReferenceOpen) private var pendingReferenceOpen = false
    @AppStorage(StoragePaths.readOnlyPreference) private var readOnlyPath = ""
    @State private var message: String?

    @AppStorage(StoragePaths.pendingFolder) private var pendingFolder = Data()
    @State private var checking = false
    @State private var showsCloudSetup = false
    @StateObject private var transfer: SettingsTransfer
    private let hostsPresetPrompt: Bool

    init(transfer: SettingsTransfer? = nil) {
        hostsPresetPrompt = transfer == nil
        _transfer = StateObject(wrappedValue: transfer ?? SettingsTransfer())
    }

    private var hasPendingChange: Bool { !pendingFolder.isEmpty || !pendingPath.isEmpty || !pendingReference.isEmpty }

    var body: some View {
        let reference = StoragePaths.reference()
        let storage = StorageLocation.root()
        PreferencePage {
            PreferenceSection("Storage folder") {
                location(storage: storage, reference: reference)
                if reference.standardizedFileURL != StoragePaths.defaultReference.standardizedFileURL || readOnlyPath == reference.standardizedFileURL.path {
                    Toggle("Allow Reference edits", isOn: Binding(get: { readOnlyPath != reference.standardizedFileURL.path }, set: { value in
                        readOnlyPath = value ? "" : reference.standardizedFileURL.path
                        NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
                    })).remileHelp("Enable editing on one Mac at a time after folder sync finishes")
                }
                if !checking && hasPendingChange {
                    HStack {
                        Text("Restart remile to apply folder changes.").font(RemileType.caption)
                        Spacer()
                        Button("Cancel changes") { pendingFolder = Data(); pendingPath = ""; pendingReference = ""; pendingReferenceOpen = false; message = nil }
                    }
                }
                if checking {
                    Text("Preparing folder…").font(RemileType.caption).foregroundStyle(.secondary)
                } else if let message {
                    Text(message).font(RemileType.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            StorageUsageSection(locations: .init(application: Bundle.main.bundleURL, data: storage,
                                                  reference: reference, support: StoragePaths.support,
                                                  overleaf: OverleafLibrary.defaultDirectory.appendingPathComponent("Projects", isDirectory: true)))
            PreferenceSection("Presets") { SettingsTransferView(transfer: transfer) }
        }
            .remileSheet(isPresented: $showsCloudSetup) { StorageSetup() }
            .remileModal(presented: hostsPresetPrompt && transfer.pending != nil) { size in
                transfer.prompt(width: size.width)
            }
    }

    private func location(storage: URL, reference: URL) -> some View {
        let folder = StoragePaths.commonFolder(storage: storage, reference: reference)
        return HStack(spacing: 10) {
            SymbolIcon(systemName: "folder").foregroundStyle(RemileStyle.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("remile Storage").font(RemileType.callout.weight(.medium)).foregroundStyle(.primary)
                if let folder {
                    Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).remileHelp(folder.path)
                } else {
                    Text(reference == StoragePaths.defaultReference && storage == StorageLocation.support ? "On this Mac" : "Separate folders")
                }
            }.font(RemileType.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if checking {
                RemileProgress().controlSize(.small).accessibilityHidden(true)
            }
            RemileCommandMenu(title: "Change remile storage location", commands: [
                .init(title: "Move Storage…") { choose(opening: false) },
                .init(title: "Open Existing Folder…") { choose(opening: true) },
                .init(title: "Set Up iCloud Drive…", enabled: !hasPendingChange) { showsCloudSetup = true }
            ]) { Text("Change") }
                .fixedSize().disabled(checking)
            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: (folder ?? reference).path)
            } label: {
                SymbolIcon(systemName: "folder")
            }.buttonStyle(RemileToolStyle()).accessibilityLabel("Show folder in Finder").remileHelp("Show in Finder")
        }
    }

    private func choose(opening: Bool) {
        guard let selected = StorageFolderPicker.choose(existing: opening) else { return }
        checking = true
        message = nil
        Task {
            defer { checking = false }
            do {
                try await Task.detached {
                    try StoragePaths.scheduleFolder(selected, opening: opening)
                }.value
            } catch { message = error.localizedDescription }
        }
    }
}
